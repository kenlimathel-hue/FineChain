;; FineChain Traffic Fine Management Contract
;; Automated traffic violation recording and penalty system
;; with officer management and revenue tracking

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant SYSTEM_NAME "FineChain Traffic System")

;; Error constants
(define-constant ERR_UNAUTHORIZED (err u100))
(define-constant ERR_FINE_NOT_FOUND (err u101))
(define-constant ERR_FINE_ALREADY_PAID (err u102))
(define-constant ERR_FINE_UNDER_APPEAL (err u103))
(define-constant ERR_INVALID_AMOUNT (err u104))
(define-constant ERR_INVALID_VIOLATION_TYPE (err u105))
(define-constant ERR_OFFICER_NOT_AUTHORIZED (err u106))
(define-constant ERR_INSUFFICIENT_PAYMENT (err u107))
(define-constant ERR_INVALID_SEVERITY (err u108))
(define-constant ERR_DAILY_LIMIT_EXCEEDED (err u109))
(define-constant ERR_FINE_EXPIRED (err u110))

;; Violation type constants
(define-constant VIOLATION_SPEEDING u1)
(define-constant VIOLATION_PARKING u2)
(define-constant VIOLATION_MOVING u3)
(define-constant VIOLATION_EQUIPMENT u4)
(define-constant VIOLATION_DOCUMENTATION u5)

;; Fine status constants
(define-constant STATUS_PENDING u1)
(define-constant STATUS_PAID u2)
(define-constant STATUS_APPEALED u3)
(define-constant STATUS_DISMISSED u4)
(define-constant STATUS_OVERDUE u5)

;; Data variables
(define-data-var fine-counter uint u0)
(define-data-var total-revenue uint u0)
(define-data-var base-fine-amount uint u50000000) ;; 50 STX in micro-STX
(define-data-var appeal-period uint u144) ;; 144 blocks (24 hours)
(define-data-var officer-daily-limit uint u50) ;; Max fines per officer per day

;; Maps
(define-map fines
  uint
  {
    violator: principal,
    officer: principal,
    violation-type: uint,
    severity: uint,
    location: (string-ascii 256),
    description: (string-ascii 512),
    amount: uint,
    issued-block: uint,
    status: uint,
    payment-block: (optional uint),
    appeal-deadline: uint
  })

(define-map authorized-officers principal bool)

(define-map officer-stats
  principal
  {
    total-fines-issued: uint,
    fines-today: uint,
    last-issue-block: uint,
    appeals-overturned: uint,
    performance-rating: uint
  })

(define-map user-violations
  principal
  {
    total-fines: uint,
    unpaid-fines: uint,
    total-amount-owed: uint,
    total-paid: uint
  })

(define-map violation-penalties
  {violation-type: uint, severity: uint}
  uint)

(define-map daily-officer-count
  {officer: principal, block-day: uint}
  uint)

;; Initialize base penalty amounts
(map-set violation-penalties {violation-type: VIOLATION_SPEEDING, severity: u1} u50000000)   ;; 50 STX minor speeding
(map-set violation-penalties {violation-type: VIOLATION_SPEEDING, severity: u2} u100000000)  ;; 100 STX moderate speeding
(map-set violation-penalties {violation-type: VIOLATION_SPEEDING, severity: u3} u200000000)  ;; 200 STX severe speeding
(map-set violation-penalties {violation-type: VIOLATION_PARKING, severity: u1} u25000000)    ;; 25 STX basic parking
(map-set violation-penalties {violation-type: VIOLATION_PARKING, severity: u2} u75000000)    ;; 75 STX severe parking
(map-set violation-penalties {violation-type: VIOLATION_MOVING, severity: u1} u60000000)     ;; 60 STX standard moving
(map-set violation-penalties {violation-type: VIOLATION_MOVING, severity: u2} u300000000)    ;; 300 STX reckless
(map-set violation-penalties {violation-type: VIOLATION_EQUIPMENT, severity: u1} u40000000)  ;; 40 STX equipment
(map-set violation-penalties {violation-type: VIOLATION_DOCUMENTATION, severity: u1} u30000000) ;; 30 STX docs

;; Administrative Functions

(define-public (authorize-officer (officer principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (map-set authorized-officers officer true)
    (map-set officer-stats officer
      {
        total-fines-issued: u0,
        fines-today: u0,
        last-issue-block: u0,
        appeals-overturned: u0,
        performance-rating: u100 ;; Start with 100% rating
      })
    (print {action: "officer-authorized", officer: officer})
    (ok true)))

(define-public (revoke-officer (officer principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (map-delete authorized-officers officer)
    (print {action: "officer-revoked", officer: officer})
    (ok true)))

(define-public (update-penalty-amount (violation-type uint) (severity uint) (new-amount uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (asserts! (and (>= violation-type u1) (<= violation-type u5)) ERR_INVALID_VIOLATION_TYPE)
    (asserts! (and (>= severity u1) (<= severity u3)) ERR_INVALID_SEVERITY)
    (asserts! (> new-amount u0) ERR_INVALID_AMOUNT)
    (map-set violation-penalties {violation-type: violation-type, severity: severity} new-amount)
    (print {action: "penalty-updated", violation-type: violation-type, severity: severity, amount: new-amount})
    (ok true)))

;; Fine Issuance

(define-public (issue-fine 
  (violator principal) 
  (violation-type uint) 
  (severity uint)
  (location (string-ascii 256))
  (description (string-ascii 512)))
  (let ((fine-id (+ (var-get fine-counter) u1))
        (officer-authorized (default-to false (map-get? authorized-officers tx-sender)))
        (penalty-amount (default-to (var-get base-fine-amount) 
                          (map-get? violation-penalties {violation-type: violation-type, severity: severity})))
        (current-block stacks-block-height)
        (appeal-deadline (+ current-block (var-get appeal-period)))
        (officer-stats-data (default-to 
          {total-fines-issued: u0, fines-today: u0, last-issue-block: u0, appeals-overturned: u0, performance-rating: u100}
          (map-get? officer-stats tx-sender)))
        (block-day (/ current-block u144)) ;; Blocks per day approximation
        (daily-count (default-to u0 (map-get? daily-officer-count {officer: tx-sender, block-day: block-day}))))
    
    ;; Validations
    (asserts! officer-authorized ERR_OFFICER_NOT_AUTHORIZED)
    (asserts! (and (>= violation-type u1) (<= violation-type u5)) ERR_INVALID_VIOLATION_TYPE)
    (asserts! (and (>= severity u1) (<= severity u3)) ERR_INVALID_SEVERITY)
    (asserts! (< daily-count (var-get officer-daily-limit)) ERR_DAILY_LIMIT_EXCEEDED)
    
    ;; Record the fine
    (map-set fines fine-id
      {
        violator: violator,
        officer: tx-sender,
        violation-type: violation-type,
        severity: severity,
        location: location,
        description: description,
        amount: penalty-amount,
        issued-block: current-block,
        status: STATUS_PENDING,
        payment-block: none,
        appeal-deadline: appeal-deadline
      })
    
    ;; Update counters
    (var-set fine-counter fine-id)
    
    ;; Update officer stats
    (map-set officer-stats tx-sender
      (merge officer-stats-data
        {
          total-fines-issued: (+ (get total-fines-issued officer-stats-data) u1),
          fines-today: (if (is-eq block-day (/ (get last-issue-block officer-stats-data) u144))
                         (+ (get fines-today officer-stats-data) u1)
                         u1),
          last-issue-block: current-block
        }))
    
    ;; Update daily count
    (map-set daily-officer-count {officer: tx-sender, block-day: block-day} (+ daily-count u1))
    
    ;; Update user violation stats
    (let ((user-stats (default-to
            {total-fines: u0, unpaid-fines: u0, total-amount-owed: u0, total-paid: u0}
            (map-get? user-violations violator))))
      (map-set user-violations violator
        (merge user-stats
          {
            total-fines: (+ (get total-fines user-stats) u1),
            unpaid-fines: (+ (get unpaid-fines user-stats) u1),
            total-amount-owed: (+ (get total-amount-owed user-stats) penalty-amount)
          })))
    
    (print {action: "fine-issued", fine-id: fine-id, violator: violator, amount: penalty-amount, officer: tx-sender})
    (ok fine-id)))

;; Fine Payment

(define-public (pay-fine (fine-id uint))
  (let ((fine-data (unwrap! (map-get? fines fine-id) ERR_FINE_NOT_FOUND))
        (payment-amount (get amount fine-data)))
    
    ;; Validations
    (asserts! (is-eq (get violator fine-data) tx-sender) ERR_UNAUTHORIZED)
    (asserts! (is-eq (get status fine-data) STATUS_PENDING) ERR_FINE_ALREADY_PAID)
    (asserts! (<= stacks-block-height (get appeal-deadline fine-data)) (err u999)) ;; Not expired
    
    ;; Process STX payment
    (try! (stx-transfer? payment-amount tx-sender (as-contract tx-sender)))
    
    ;; Update fine status
    (map-set fines fine-id
      (merge fine-data
        {
          status: STATUS_PAID,
          payment-block: (some stacks-block-height)
        }))
    
    ;; Update revenue tracking
    (var-set total-revenue (+ (var-get total-revenue) payment-amount))
    
    ;; Update user stats
    (let ((user-stats (unwrap! (map-get? user-violations tx-sender) (err u404))))
      (map-set user-violations tx-sender
        (merge user-stats
          {
            unpaid-fines: (- (get unpaid-fines user-stats) u1),
            total-amount-owed: (- (get total-amount-owed user-stats) payment-amount),
            total-paid: (+ (get total-paid user-stats) payment-amount)
          })))
    
    (print {action: "fine-paid", fine-id: fine-id, amount: payment-amount, payer: tx-sender})
    (ok true)))

;; Fine Status Management

(define-public (mark-fine-appealed (fine-id uint))
  (let ((fine-data (unwrap! (map-get? fines fine-id) ERR_FINE_NOT_FOUND)))
    ;; Only contract owner or DAO contract can mark as appealed
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (asserts! (is-eq (get status fine-data) STATUS_PENDING) ERR_FINE_ALREADY_PAID)
    
    (map-set fines fine-id
      (merge fine-data {status: STATUS_APPEALED}))
    
    (print {action: "fine-appealed", fine-id: fine-id})
    (ok true)))

(define-public (dismiss-fine (fine-id uint))
  (let ((fine-data (unwrap! (map-get? fines fine-id) ERR_FINE_NOT_FOUND))
        (fine-amount (get amount fine-data))
        (violator (get violator fine-data))
        (officer (get officer fine-data)))
    
    ;; Only contract owner can dismiss fines (typically after DAO vote)
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    
    ;; Update fine status
    (map-set fines fine-id
      (merge fine-data {status: STATUS_DISMISSED}))
    
    ;; Update user stats (reduce owed amount)
    (let ((user-stats (default-to
            {total-fines: u0, unpaid-fines: u0, total-amount-owed: u0, total-paid: u0}
            (map-get? user-violations violator))))
      (map-set user-violations violator
        (merge user-stats
          {
            unpaid-fines: (if (> (get unpaid-fines user-stats) u0)
                            (- (get unpaid-fines user-stats) u1)
                            u0),
            total-amount-owed: (if (>= (get total-amount-owed user-stats) fine-amount)
                                (- (get total-amount-owed user-stats) fine-amount)
                                u0)
          })))
    
    ;; Update officer appeal stats
    (let ((officer-data (default-to
            {total-fines-issued: u0, fines-today: u0, last-issue-block: u0, appeals-overturned: u0, performance-rating: u100}
            (map-get? officer-stats officer))))
      (map-set officer-stats officer
        (merge officer-data
          {
            appeals-overturned: (+ (get appeals-overturned officer-data) u1),
            performance-rating: (if (> (get performance-rating officer-data) u5)
                                  (- (get performance-rating officer-data) u5)
                                  u0)
          })))
    
    (print {action: "fine-dismissed", fine-id: fine-id, violator: violator, officer: officer})
    (ok true)))

;; Read-only functions

(define-read-only (get-fine-info (fine-id uint))
  (map-get? fines fine-id))

(define-read-only (get-user-violations (user principal))
  (map-get? user-violations user))

(define-read-only (get-officer-stats (officer principal))
  (map-get? officer-stats officer))

(define-read-only (is-authorized-officer (officer principal))
  (default-to false (map-get? authorized-officers officer)))

(define-read-only (get-violation-penalty (violation-type uint) (severity uint))
  (map-get? violation-penalties {violation-type: violation-type, severity: severity}))

(define-read-only (get-system-stats)
  {
    total-fines-issued: (var-get fine-counter),
    total-revenue: (var-get total-revenue),
    base-fine-amount: (var-get base-fine-amount),
    appeal-period: (var-get appeal-period),
    officer-daily-limit: (var-get officer-daily-limit)
  })

(define-read-only (get-fine-statistics)
  (let ((total-fines (var-get fine-counter)))
    {
      total-fines-issued: total-fines,
      total-revenue-collected: (var-get total-revenue),
      average-fine-amount: (if (> total-fines u0)
                            (/ (var-get total-revenue) total-fines)
                            u0),
      current-block: stacks-block-height
    }))

;; Revenue distribution (simplified - in reality would integrate with city systems)
(define-public (distribute-revenue (infrastructure-amount uint) (safety-amount uint) (maintenance-amount uint) (treasury-amount uint))
  (let ((total-distribution (+ (+ infrastructure-amount safety-amount) (+ maintenance-amount treasury-amount)))
        (available-revenue (var-get total-revenue)))
    
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (asserts! (<= total-distribution available-revenue) ERR_INSUFFICIENT_PAYMENT)
    
    ;; In a real implementation, would transfer to different city wallets
    ;; For now, just track the distribution
    (var-set total-revenue (- available-revenue total-distribution))
    
    (print {
      action: "revenue-distributed",
      infrastructure: infrastructure-amount,
      safety: safety-amount,
      maintenance: maintenance-amount,
      treasury: treasury-amount,
      remaining: (var-get total-revenue)
    })
    
    (ok true)))

;; System maintenance functions

(define-public (update-system-parameters (new-appeal-period uint) (new-daily-limit uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (asserts! (and (>= new-appeal-period u72) (<= new-appeal-period u1008)) ERR_INVALID_AMOUNT) ;; 12 hours to 1 week
    (asserts! (and (>= new-daily-limit u10) (<= new-daily-limit u200)) ERR_INVALID_AMOUNT) ;; Reasonable limits
    
    (var-set appeal-period new-appeal-period)
    (var-set officer-daily-limit new-daily-limit)
    
    (print {action: "system-parameters-updated", appeal-period: new-appeal-period, daily-limit: new-daily-limit})
    (ok true)))

;; title: traffic-fines
;; version:
;; summary:
;; description:

;; traits
;;

;; token definitions
;;

;; constants
;;

;; data vars
;;

;; data maps
;;

;; public functions
;;

;; read only functions
;;

;; private functions
;;

