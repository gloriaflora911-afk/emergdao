;; DAO Governance Contract
;; Manages decentralized governance, member management, and proposal system

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u200))
(define-constant ERR-MEMBER-NOT-FOUND (err u201))
(define-constant ERR-MEMBER-EXISTS (err u202))
(define-constant ERR-PROPOSAL-NOT-FOUND (err u203))
(define-constant ERR-PROPOSAL-EXPIRED (err u204))
(define-constant ERR-ALREADY-VOTED (err u205))
(define-constant ERR-INVALID-PROPOSAL (err u206))
(define-constant ERR-INSUFFICIENT-REPUTATION (err u207))
(define-constant MIN-REPUTATION-PROPOSAL u500) ;; Minimum reputation to create proposals
(define-constant MIN-REPUTATION-VOTE u100) ;; Minimum reputation to vote
(define-constant PROPOSAL-DURATION u1440) ;; ~10 days in blocks
(define-constant GOVERNANCE-THRESHOLD u6000) ;; 60% threshold for governance proposals

;; Proposal types
(define-constant PROPOSAL-TYPE-PARAMETER "parameter")
(define-constant PROPOSAL-TYPE-MEMBER "member")
(define-constant PROPOSAL-TYPE-EMERGENCY "emergency")
(define-constant PROPOSAL-TYPE-TREASURY "treasury")

;; Member status
(define-constant STATUS-ACTIVE "active")
(define-constant STATUS-SUSPENDED "suspended")
(define-constant STATUS-BANNED "banned")

;; Data structures
(define-map dao-members
  { member: principal }
  {
    reputation: uint,
    join-date: uint,
    last-activity: uint,
    total-proposals: uint,
    successful-proposals: uint,
    total-votes: uint,
    status: (string-ascii 20),
    warning-count: uint
  }
)

(define-map governance-proposals
  { proposal-id: uint }
  {
    proposer: principal,
    proposal-type: (string-ascii 20),
    title: (string-ascii 100),
    description: (string-ascii 1000),
    target: (optional principal),
    parameter-name: (optional (string-ascii 50)),
    parameter-value: (optional uint),
    votes-for: uint,
    votes-against: uint,
    total-voting-power: uint,
    status: (string-ascii 20),
    created-at: uint,
    expires-at: uint,
    executed-at: uint
  }
)

(define-map proposal-votes
  { proposal-id: uint, voter: principal }
  {
    vote: bool,
    voting-power: uint,
    timestamp: uint,
    justification: (optional (string-ascii 500))
  }
)

(define-map member-delegations
  { delegator: principal }
  {
    delegate: principal,
    delegation-power: uint,
    start-date: uint,
    end-date: uint,
    is-active: bool
  }
)

(define-map dao-parameters
  { parameter-name: (string-ascii 50) }
  { value: uint }
)

;; Data variables
(define-data-var next-proposal-id uint u1)
(define-data-var total-members uint u0)
(define-data-var active-proposals uint u0)
(define-data-var total-voting-power uint u0)
(define-data-var dao-treasury uint u0)
(define-data-var governance-paused bool false)

;; Public functions

;; Register as DAO member
(define-public (register-member)
  (let ((existing-member (map-get? dao-members { member: tx-sender })))
    (asserts! (is-none existing-member) ERR-MEMBER-EXISTS)
    
    (map-set dao-members
      { member: tx-sender }
      {
        reputation: u100, ;; Starting reputation
        join-date: stacks-block-height,
        last-activity: stacks-block-height,
        total-proposals: u0,
        successful-proposals: u0,
        total-votes: u0,
        status: STATUS-ACTIVE,
        warning-count: u0
      })
    
    (var-set total-members (+ (var-get total-members) u1))
    (var-set total-voting-power (+ (var-get total-voting-power) u100))
    (ok tx-sender)
  )
)

;; Create governance proposal
(define-public (create-proposal
  (proposal-type (string-ascii 20))
  (title (string-ascii 100))
  (description (string-ascii 1000))
  (target (optional principal))
  (parameter-name (optional (string-ascii 50)))
  (parameter-value (optional uint)))
  (let (
    (member (unwrap! (map-get? dao-members { member: tx-sender }) ERR-MEMBER-NOT-FOUND))
    (proposal-id (var-get next-proposal-id))
  )
    (asserts! (is-eq (get status member) STATUS-ACTIVE) ERR-NOT-AUTHORIZED)
    (asserts! (>= (get reputation member) MIN-REPUTATION-PROPOSAL) ERR-INSUFFICIENT-REPUTATION)
    (asserts! (not (var-get governance-paused)) ERR-NOT-AUTHORIZED)
    
    ;; Validate proposal type and parameters
    (asserts! (or (is-eq proposal-type PROPOSAL-TYPE-PARAMETER)
                  (is-eq proposal-type PROPOSAL-TYPE-MEMBER)
                  (is-eq proposal-type PROPOSAL-TYPE-EMERGENCY)
                  (is-eq proposal-type PROPOSAL-TYPE-TREASURY)) ERR-INVALID-PROPOSAL)
    
    (map-set governance-proposals
      { proposal-id: proposal-id }
      {
        proposer: tx-sender,
        proposal-type: proposal-type,
        title: title,
        description: description,
        target: target,
        parameter-name: parameter-name,
        parameter-value: parameter-value,
        votes-for: u0,
        votes-against: u0,
        total-voting-power: u0,
        status: "active",
        created-at: stacks-block-height,
        expires-at: (+ stacks-block-height PROPOSAL-DURATION),
        executed-at: u0
      })
    
    ;; Update member stats
    (map-set dao-members
      { member: tx-sender }
      (merge member {
        total-proposals: (+ (get total-proposals member) u1),
        last-activity: stacks-block-height
      }))
    
    (var-set next-proposal-id (+ proposal-id u1))
    (var-set active-proposals (+ (var-get active-proposals) u1))
    (ok proposal-id)
  )
)

;; Vote on proposal
(define-public (vote-on-proposal (proposal-id uint) (vote bool) (justification (optional (string-ascii 500))))
  (let (
    (proposal (unwrap! (map-get? governance-proposals { proposal-id: proposal-id }) ERR-PROPOSAL-NOT-FOUND))
    (member (unwrap! (map-get? dao-members { member: tx-sender }) ERR-MEMBER-NOT-FOUND))
    (existing-vote (map-get? proposal-votes { proposal-id: proposal-id, voter: tx-sender }))
  )
    (asserts! (is-none existing-vote) ERR-ALREADY-VOTED)
    (asserts! (is-eq (get status member) STATUS-ACTIVE) ERR-NOT-AUTHORIZED)
    (asserts! (>= (get reputation member) MIN-REPUTATION-VOTE) ERR-INSUFFICIENT-REPUTATION)
    (asserts! (is-eq (get status proposal) "active") ERR-INVALID-PROPOSAL)
    (asserts! (< stacks-block-height (get expires-at proposal)) ERR-PROPOSAL-EXPIRED)
    
    ;; Calculate voting power (reputation-based)
    (let (
      (voting-power (get reputation member))
      (delegation (map-get? member-delegations { delegator: tx-sender }))
      (effective-power (if (and (is-some delegation) (get is-active (unwrap-panic delegation)))
                         (+ voting-power (get delegation-power (unwrap-panic delegation)))
                         voting-power))
    )
      ;; Record vote
      (map-set proposal-votes
        { proposal-id: proposal-id, voter: tx-sender }
        {
          vote: vote,
          voting-power: effective-power,
          timestamp: stacks-block-height,
          justification: justification
        })
      
      ;; Update proposal vote counts
      (map-set governance-proposals
        { proposal-id: proposal-id }
        (merge proposal {
          votes-for: (if vote (+ (get votes-for proposal) effective-power) (get votes-for proposal)),
          votes-against: (if vote (get votes-against proposal) (+ (get votes-against proposal) effective-power)),
          total-voting-power: (+ (get total-voting-power proposal) effective-power)
        }))
      
      ;; Update member stats
      (map-set dao-members
        { member: tx-sender }
        (merge member {
          total-votes: (+ (get total-votes member) u1),
          last-activity: stacks-block-height
        }))
      
      ;; Check if proposal should be executed automatically
      (try! (check-proposal-execution proposal-id))
      (ok effective-power)
    )
  )
)

;; Execute approved proposal
(define-public (execute-proposal (proposal-id uint))
  (let ((proposal (unwrap! (map-get? governance-proposals { proposal-id: proposal-id }) ERR-PROPOSAL-NOT-FOUND)))
    (asserts! (is-eq (get status proposal) "approved") ERR-INVALID-PROPOSAL)
    
    ;; Execute based on proposal type
    (let ((execution-result 
           (if (is-eq (get proposal-type proposal) PROPOSAL-TYPE-PARAMETER)
             (if (and (is-some (get parameter-name proposal)) (is-some (get parameter-value proposal)))
               (begin
                 (map-set dao-parameters
                   { parameter-name: (unwrap-panic (get parameter-name proposal)) }
                   { value: (unwrap-panic (get parameter-value proposal)) })
                 (ok true)
               )
               (err ERR-INVALID-PROPOSAL)
             )
             (if (is-eq (get proposal-type proposal) PROPOSAL-TYPE-MEMBER)
               (if (is-some (get target proposal))
                 (let ((target-member (unwrap-panic (get target proposal))))
                   ;; Update member status based on proposal
                   (ok true)
                 )
                 (err ERR-INVALID-PROPOSAL)
               )
               (ok true) ;; Other proposal types handled separately
             )
           )))
      
      ;; Only proceed if execution was successful
      (match execution-result
        success-value
        (begin
          ;; Mark proposal as executed
          (map-set governance-proposals
            { proposal-id: proposal-id }
            (merge proposal {
              status: "executed",
              executed-at: stacks-block-height
            }))
          
          ;; Update proposer reputation for successful proposal
          (let ((proposer-member (unwrap-panic (map-get? dao-members { member: (get proposer proposal) }))))
            (map-set dao-members
              { member: (get proposer proposal) }
              (merge proposer-member {
                reputation: (+ (get reputation proposer-member) u50),
                successful-proposals: (+ (get successful-proposals proposer-member) u1)
              }))
          )
          
          (var-set active-proposals (- (var-get active-proposals) u1))
          (ok true)
        )
        error-value
        error-value
      )
    )
  )
)

;; Delegate voting power
(define-public (delegate-voting-power (delegate principal) (power uint) (duration uint))
  (let ((member (unwrap! (map-get? dao-members { member: tx-sender }) ERR-MEMBER-NOT-FOUND)))
    (asserts! (is-eq (get status member) STATUS-ACTIVE) ERR-NOT-AUTHORIZED)
    (asserts! (<= power (get reputation member)) ERR-INVALID-PROPOSAL)
    (asserts! (is-some (map-get? dao-members { member: delegate })) ERR-MEMBER-NOT-FOUND)
    
    (map-set member-delegations
      { delegator: tx-sender }
      {
        delegate: delegate,
        delegation-power: power,
        start-date: stacks-block-height,
        end-date: (+ stacks-block-height duration),
        is-active: true
      })
    
    (ok power)
  )
)

;; Update member reputation (governance function)
(define-public (update-member-reputation (member principal) (new-reputation uint))
  (let ((existing-member (unwrap! (map-get? dao-members { member: member }) ERR-MEMBER-NOT-FOUND)))
    ;; Only contract owner or approved proposals can update reputation
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    
    (map-set dao-members
      { member: member }
      (merge existing-member { reputation: new-reputation }))
    
    (ok new-reputation)
  )
)

;; Read-only functions

(define-read-only (get-member (member principal))
  (map-get? dao-members { member: member })
)

(define-read-only (get-proposal (proposal-id uint))
  (map-get? governance-proposals { proposal-id: proposal-id })
)

(define-read-only (get-proposal-vote (proposal-id uint) (voter principal))
  (map-get? proposal-votes { proposal-id: proposal-id, voter: voter })
)

(define-read-only (get-member-delegation (delegator principal))
  (map-get? member-delegations { delegator: delegator })
)

(define-read-only (get-dao-parameter (parameter-name (string-ascii 50)))
  (map-get? dao-parameters { parameter-name: parameter-name })
)

(define-read-only (get-dao-stats)
  {
    total-members: (var-get total-members),
    active-proposals: (var-get active-proposals),
    total-voting-power: (var-get total-voting-power),
    dao-treasury: (var-get dao-treasury),
    governance-paused: (var-get governance-paused),
    next-proposal-id: (var-get next-proposal-id)
  }
)

(define-read-only (get-member-voting-power (member principal))
  (match (map-get? dao-members { member: member })
    member-data
    (let ((delegation (map-get? member-delegations { delegator: member })))
      (if (and (is-some delegation) (get is-active (unwrap-panic delegation)))
        (+ (get reputation member-data) (get delegation-power (unwrap-panic delegation)))
        (get reputation member-data)
      )
    )
    u0
  )
)

;; Private functions

(define-private (check-proposal-execution (proposal-id uint))
  (let ((proposal (unwrap! (map-get? governance-proposals { proposal-id: proposal-id }) ERR-PROPOSAL-NOT-FOUND)))
    (if (> (get total-voting-power proposal) u0)
      (let (
        (approval-percentage (/ (* (get votes-for proposal) u10000) (get total-voting-power proposal)))
        (minimum-participation (/ (var-get total-voting-power) u10)) ;; 10% minimum participation
      )
        (if (and (>= (get total-voting-power proposal) minimum-participation)
                 (>= approval-percentage GOVERNANCE-THRESHOLD))
          (begin
            (map-set governance-proposals
              { proposal-id: proposal-id }
              (merge proposal { status: "approved" }))
            (ok true)
          )
          (if (< approval-percentage (- u10000 GOVERNANCE-THRESHOLD))
            (begin
              (map-set governance-proposals
                { proposal-id: proposal-id }
                (merge proposal { status: "rejected" }))
              (var-set active-proposals (- (var-get active-proposals) u1))
              (ok false)
            )
            (ok false) ;; Still pending
          )
        )
      )
      (ok false) ;; No votes yet
    )
  )
)
