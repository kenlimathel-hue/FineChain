;; FineChain DAO Voting Contract
;; Community governance for traffic fine appeals and system policy
;; Independent voting system without cross-contract calls

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant DAO_NAME "FineChain Community DAO")

;; Error constants
(define-constant ERR_UNAUTHORIZED (err u200))
(define-constant ERR_APPEAL_NOT_FOUND (err u201))
(define-constant ERR_APPEAL_EXPIRED (err u202))
(define-constant ERR_APPEAL_NOT_ACTIVE (err u203))
(define-constant ERR_ALREADY_VOTED (err u204))
(define-constant ERR_INSUFFICIENT_VOTING_POWER (err u205))
(define-constant ERR_APPEAL_NOT_PASSED (err u206))
(define-constant ERR_APPEAL_ALREADY_EXECUTED (err u207))
(define-constant ERR_INVALID_APPEAL_DURATION (err u208))
(define-constant ERR_INVALID_AMOUNT (err u209))
(define-constant ERR_QUORUM_NOT_MET (err u210))
(define-constant ERR_PROPOSAL_NOT_FOUND (err u211))
(define-constant ERR_MEMBER_NOT_FOUND (err u212))

;; Appeal and proposal status constants
(define-constant STATUS_ACTIVE u1)
(define-constant STATUS_PASSED u2)
(define-constant STATUS_FAILED u3)
(define-constant STATUS_EXECUTED u4)
(define-constant STATUS_EXPIRED u5)

;; Appeal/Proposal types
(define-constant TYPE_FINE_APPEAL u1)
(define-constant TYPE_POLICY_CHANGE u2)
(define-constant TYPE_OFFICER_EVALUATION u3)
(define-constant TYPE_PENALTY_ADJUSTMENT u4)

;; Voting parameters
(define-data-var appeal-counter uint u0)
(define-data-var proposal-counter uint u0)
(define-data-var voting-period uint u144) ;; 144 blocks (~24 hours)
(define-data-var quorum-percentage uint u30) ;; 30% of active members
(define-data-var approval-threshold uint u60) ;; 60% approval needed
(define-data-var min-voting-power uint u100) ;; Minimum power to vote

;; Member and voting tracking
(define-data-var total-active-members uint u0)
(define-data-var total-voting-power uint u0)

;; Maps for fine appeals
(define-map fine-appeals
  uint
  {
    fine-id: uint,
    appellant: principal,
    reason: (string-ascii 512),
    evidence: (string-ascii 1024),
    fine-amount: uint,
    officer: principal,
    violation-type: uint,
    start-block: uint,
    end-block: uint,
    votes-for: uint,
    votes-against: uint,
    total-votes: uint,
    status: uint,
    executed-block: (optional uint)
  })

;; Maps for general proposals
(define-map proposals
  uint
  {
    title: (string-ascii 256),
    description: (string-ascii 1024),
    proposer: principal,
    proposal-type: uint,
    target-value: uint,
    parameter-name: (string-ascii 64),
    start-block: uint,
    end-block: uint,
    votes-for: uint,
    votes-against: uint,
    total-votes: uint,
    status: uint,
    executed-block: (optional uint)
  })

;; Voting records for appeals
(define-map appeal-votes
  {appeal-id: uint, voter: principal}
  {vote: bool, voting-power: uint, block-height: uint})

;; Voting records for proposals
(define-map proposal-votes
  {proposal-id: uint, voter: principal}
  {vote: bool, voting-power: uint, block-height: uint})

;; DAO member information
(define-map dao-members
  principal
  {
    voting-power: uint,
    reputation: uint,
    join-block: uint,
    total-votes-cast: uint,
    appeals-submitted: uint,
    proposals-submitted: uint,
    is-active: bool
  })

;; Officer evaluation records
(define-map officer-evaluations
  principal
  {
    evaluation-id: uint,
    total-ratings: uint,
    rating-sum: uint,
    last-evaluation: uint,
    complaints: uint,
    commendations: uint
  })

;; Member Management

(define-public (register-member (initial-power uint))
  (let ((member-exists (is-some (map-get? dao-members tx-sender))))
    (asserts! (not member-exists) (err u300)) ;; Member already exists
    (asserts! (>= initial-power (var-get min-voting-power)) ERR_INSUFFICIENT_VOTING_POWER)
    
    ;; Register new member
    (map-set dao-members tx-sender
      {
        voting-power: initial-power,
        reputation: u100, ;; Start with neutral reputation
        join-block: stacks-block-height,
        total-votes-cast: u0,
        appeals-submitted: u0,
        proposals-submitted: u0,
        is-active: true
      })
    
    ;; Update totals
    (var-set total-active-members (+ (var-get total-active-members) u1))
    (var-set total-voting-power (+ (var-get total-voting-power) initial-power))
    
    (print {action: "member-registered", member: tx-sender, power: initial-power})
    (ok true)))

(define-public (update-member-power (member principal) (new-power uint))
  (let ((member-data (unwrap! (map-get? dao-members member) ERR_MEMBER_NOT_FOUND))
        (old-power (get voting-power member-data)))
    
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (asserts! (>= new-power u0) ERR_INVALID_AMOUNT)
    
    ;; Update member power
    (map-set dao-members member
      (merge member-data {voting-power: new-power}))
    
    ;; Update total voting power
    (var-set total-voting-power (+ (- (var-get total-voting-power) old-power) new-power))
    
    (print {action: "member-power-updated", member: member, old-power: old-power, new-power: new-power})
    (ok true)))

;; Fine Appeal System

(define-public (submit-fine-appeal
  (fine-id uint)
  (fine-amount uint)
  (officer principal)
  (violation-type uint)
  (reason (string-ascii 512))
  (evidence (string-ascii 1024))
  (duration uint))
  (let ((appeal-id (+ (var-get appeal-counter) u1))
        (member-data (unwrap! (map-get? dao-members tx-sender) ERR_MEMBER_NOT_FOUND))
        (start-block stacks-block-height)
        (end-block (+ start-block duration)))
    
    ;; Validations
    (asserts! (get is-active member-data) ERR_UNAUTHORIZED)
    (asserts! (>= (get voting-power member-data) (var-get min-voting-power)) ERR_INSUFFICIENT_VOTING_POWER)
    (asserts! (and (>= duration u72) (<= duration u1008)) ERR_INVALID_APPEAL_DURATION) ;; 12 hours to 1 week
    
    ;; Create appeal record
    (map-set fine-appeals appeal-id
      {
        fine-id: fine-id,
        appellant: tx-sender,
        reason: reason,
        evidence: evidence,
        fine-amount: fine-amount,
        officer: officer,
        violation-type: violation-type,
        start-block: start-block,
        end-block: end-block,
        votes-for: u0,
        votes-against: u0,
        total-votes: u0,
        status: STATUS_ACTIVE,
        executed-block: none
      })
    
    ;; Update counters
    (var-set appeal-counter appeal-id)
    
    ;; Update member stats
    (map-set dao-members tx-sender
      (merge member-data
        {appeals-submitted: (+ (get appeals-submitted member-data) u1)}))
    
    (print {action: "appeal-submitted", appeal-id: appeal-id, fine-id: fine-id, appellant: tx-sender})
    (ok appeal-id)))

(define-public (vote-on-appeal (appeal-id uint) (vote bool))
  (let ((appeal-data (unwrap! (map-get? fine-appeals appeal-id) ERR_APPEAL_NOT_FOUND))
        (member-data (unwrap! (map-get? dao-members tx-sender) ERR_MEMBER_NOT_FOUND))
        (voter-power (get voting-power member-data))
        (vote-key {appeal-id: appeal-id, voter: tx-sender}))
    
    ;; Validations
    (asserts! (get is-active member-data) ERR_UNAUTHORIZED)
    (asserts! (is-eq (get status appeal-data) STATUS_ACTIVE) ERR_APPEAL_NOT_ACTIVE)
    (asserts! (<= stacks-block-height (get end-block appeal-data)) ERR_APPEAL_EXPIRED)
    (asserts! (is-none (map-get? appeal-votes vote-key)) ERR_ALREADY_VOTED)
    (asserts! (> voter-power u0) ERR_INSUFFICIENT_VOTING_POWER)
    
    ;; Record the vote
    (map-set appeal-votes vote-key
      {
        vote: vote,
        voting-power: voter-power,
        block-height: stacks-block-height
      })
    
    ;; Update appeal vote counts
    (let ((new-votes-for (if vote (+ (get votes-for appeal-data) voter-power) (get votes-for appeal-data)))
          (new-votes-against (if (not vote) (+ (get votes-against appeal-data) voter-power) (get votes-against appeal-data)))
          (new-total-votes (+ (get total-votes appeal-data) voter-power)))
      
      (map-set fine-appeals appeal-id
        (merge appeal-data
          {
            votes-for: new-votes-for,
            votes-against: new-votes-against,
            total-votes: new-total-votes
          }))
      
      ;; Update member vote count
      (map-set dao-members tx-sender
        (merge member-data
          {total-votes-cast: (+ (get total-votes-cast member-data) u1)}))
      
      (print {action: "appeal-vote-cast", appeal-id: appeal-id, voter: tx-sender, vote: vote, power: voter-power})
      (ok true))))

(define-public (finalize-appeal (appeal-id uint))
  (let ((appeal-data (unwrap! (map-get? fine-appeals appeal-id) ERR_APPEAL_NOT_FOUND))
        (required-quorum (/ (* (var-get total-voting-power) (var-get quorum-percentage)) u100))
        (votes-for (get votes-for appeal-data))
        (votes-against (get votes-against appeal-data))
        (total-votes (get total-votes appeal-data)))
    
    ;; Validations
    (asserts! (is-eq (get status appeal-data) STATUS_ACTIVE) ERR_APPEAL_NOT_ACTIVE)
    (asserts! (> stacks-block-height (get end-block appeal-data)) ERR_APPEAL_EXPIRED)
    
    ;; Check quorum and determine result
    (let ((quorum-met (>= total-votes required-quorum))
          (approval-percentage (if (> total-votes u0) (/ (* votes-for u100) total-votes) u0))
          (passed (and quorum-met (>= approval-percentage (var-get approval-threshold))))
          (new-status (if passed STATUS_PASSED STATUS_FAILED)))
      
      (map-set fine-appeals appeal-id
        (merge appeal-data {status: new-status}))
      
      (print {action: "appeal-finalized", appeal-id: appeal-id, passed: passed, 
              votes-for: votes-for, votes-against: votes-against, quorum-met: quorum-met})
      (ok passed))))

;; General Proposal System

(define-public (submit-proposal
  (title (string-ascii 256))
  (description (string-ascii 1024))
  (proposal-type uint)
  (target-value uint)
  (parameter-name (string-ascii 64))
  (duration uint))
  (let ((proposal-id (+ (var-get proposal-counter) u1))
        (member-data (unwrap! (map-get? dao-members tx-sender) ERR_MEMBER_NOT_FOUND))
        (start-block stacks-block-height)
        (end-block (+ start-block duration)))
    
    ;; Validations
    (asserts! (get is-active member-data) ERR_UNAUTHORIZED)
    (asserts! (>= (get voting-power member-data) (var-get min-voting-power)) ERR_INSUFFICIENT_VOTING_POWER)
    (asserts! (and (>= duration u144) (<= duration u1008)) ERR_INVALID_APPEAL_DURATION)
    (asserts! (and (>= proposal-type u1) (<= proposal-type u4)) ERR_INVALID_AMOUNT)
    
    ;; Create proposal record
    (map-set proposals proposal-id
      {
        title: title,
        description: description,
        proposer: tx-sender,
        proposal-type: proposal-type,
        target-value: target-value,
        parameter-name: parameter-name,
        start-block: start-block,
        end-block: end-block,
        votes-for: u0,
        votes-against: u0,
        total-votes: u0,
        status: STATUS_ACTIVE,
        executed-block: none
      })
    
    ;; Update counters
    (var-set proposal-counter proposal-id)
    
    ;; Update member stats
    (map-set dao-members tx-sender
      (merge member-data
        {proposals-submitted: (+ (get proposals-submitted member-data) u1)}))
    
    (print {action: "proposal-submitted", proposal-id: proposal-id, proposer: tx-sender, type: proposal-type})
    (ok proposal-id)))

(define-public (vote-on-proposal (proposal-id uint) (vote bool))
  (let ((proposal-data (unwrap! (map-get? proposals proposal-id) ERR_PROPOSAL_NOT_FOUND))
        (member-data (unwrap! (map-get? dao-members tx-sender) ERR_MEMBER_NOT_FOUND))
        (voter-power (get voting-power member-data))
        (vote-key {proposal-id: proposal-id, voter: tx-sender}))
    
    ;; Validations
    (asserts! (get is-active member-data) ERR_UNAUTHORIZED)
    (asserts! (is-eq (get status proposal-data) STATUS_ACTIVE) ERR_APPEAL_NOT_ACTIVE)
    (asserts! (<= stacks-block-height (get end-block proposal-data)) ERR_APPEAL_EXPIRED)
    (asserts! (is-none (map-get? proposal-votes vote-key)) ERR_ALREADY_VOTED)
    (asserts! (> voter-power u0) ERR_INSUFFICIENT_VOTING_POWER)
    
    ;; Record the vote
    (map-set proposal-votes vote-key
      {
        vote: vote,
        voting-power: voter-power,
        block-height: stacks-block-height
      })
    
    ;; Update proposal vote counts
    (let ((new-votes-for (if vote (+ (get votes-for proposal-data) voter-power) (get votes-for proposal-data)))
          (new-votes-against (if (not vote) (+ (get votes-against proposal-data) voter-power) (get votes-against proposal-data)))
          (new-total-votes (+ (get total-votes proposal-data) voter-power)))
      
      (map-set proposals proposal-id
        (merge proposal-data
          {
            votes-for: new-votes-for,
            votes-against: new-votes-against,
            total-votes: new-total-votes
          }))
      
      ;; Update member vote count
      (map-set dao-members tx-sender
        (merge member-data
          {total-votes-cast: (+ (get total-votes-cast member-data) u1)}))
      
      (print {action: "proposal-vote-cast", proposal-id: proposal-id, voter: tx-sender, vote: vote, power: voter-power})
      (ok true))))

;; Officer Evaluation System

(define-public (evaluate-officer (officer principal) (rating uint) (comment (string-ascii 256)))
  (let ((member-data (unwrap! (map-get? dao-members tx-sender) ERR_MEMBER_NOT_FOUND))
        (eval-data (default-to
          {evaluation-id: u0, total-ratings: u0, rating-sum: u0, last-evaluation: u0, complaints: u0, commendations: u0}
          (map-get? officer-evaluations officer))))
    
    ;; Validations
    (asserts! (get is-active member-data) ERR_UNAUTHORIZED)
    (asserts! (and (>= rating u1) (<= rating u10)) ERR_INVALID_AMOUNT) ;; 1-10 rating scale
    
    ;; Update officer evaluation
    (map-set officer-evaluations officer
      (merge eval-data
        {
          total-ratings: (+ (get total-ratings eval-data) u1),
          rating-sum: (+ (get rating-sum eval-data) rating),
          last-evaluation: stacks-block-height,
          complaints: (if (< rating u5) (+ (get complaints eval-data) u1) (get complaints eval-data)),
          commendations: (if (> rating u8) (+ (get commendations eval-data) u1) (get commendations eval-data))
        }))
    
    (print {action: "officer-evaluated", officer: officer, rating: rating, evaluator: tx-sender})
    (ok true)))

;; Read-only functions

(define-read-only (get-appeal-info (appeal-id uint))
  (map-get? fine-appeals appeal-id))

(define-read-only (get-proposal-info (proposal-id uint))
  (map-get? proposals proposal-id))

(define-read-only (get-member-info (member principal))
  (map-get? dao-members member))

(define-read-only (get-officer-evaluation (officer principal))
  (map-get? officer-evaluations officer))

(define-read-only (get-appeal-vote (appeal-id uint) (voter principal))
  (map-get? appeal-votes {appeal-id: appeal-id, voter: voter}))

(define-read-only (get-proposal-vote (proposal-id uint) (voter principal))
  (map-get? proposal-votes {proposal-id: proposal-id, voter: voter}))

(define-read-only (get-dao-stats)
  {
    total-appeals: (var-get appeal-counter),
    total-proposals: (var-get proposal-counter),
    active-members: (var-get total-active-members),
    total-voting-power: (var-get total-voting-power),
    voting-period: (var-get voting-period),
    quorum-percentage: (var-get quorum-percentage),
    approval-threshold: (var-get approval-threshold)
  })

;; Administrative functions

(define-public (update-voting-parameters (new-voting-period uint) (new-quorum uint) (new-threshold uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (asserts! (and (>= new-voting-period u72) (<= new-voting-period u1008)) ERR_INVALID_AMOUNT)
    (asserts! (and (>= new-quorum u10) (<= new-quorum u80)) ERR_INVALID_AMOUNT)
    (asserts! (and (>= new-threshold u51) (<= new-threshold u90)) ERR_INVALID_AMOUNT)
    
    (var-set voting-period new-voting-period)
    (var-set quorum-percentage new-quorum)
    (var-set approval-threshold new-threshold)
    
    (print {action: "voting-parameters-updated", period: new-voting-period, 
            quorum: new-quorum, threshold: new-threshold})
    (ok true)))

;; title: dao-voting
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

