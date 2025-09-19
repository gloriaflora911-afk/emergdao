;; Emergency Fund Contract
;; Manages community emergency fund pool and distribution system

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-INVALID-AMOUNT (err u101))
(define-constant ERR-REQUEST-NOT-FOUND (err u102))
(define-constant ERR-REQUEST-ALREADY-PROCESSED (err u103))
(define-constant ERR-INSUFFICIENT-FUNDS (err u104))
(define-constant ERR-INVALID-STATUS (err u105))
(define-constant ERR-NOT-MEMBER (err u106))
(define-constant MIN-CONTRIBUTION u100000) ;; 0.1 STX minimum
(define-constant MAX-REQUEST-AMOUNT u50000000) ;; 50 STX maximum per request

;; Request statuses
(define-constant STATUS-PENDING "pending")
(define-constant STATUS-APPROVED "approved")
(define-constant STATUS-REJECTED "rejected")
(define-constant STATUS-DISTRIBUTED "distributed")

;; Data structures
(define-map emergency-requests
  { request-id: uint }
  {
    requester: principal,
    amount: uint,
    description: (string-ascii 500),
    category: (string-ascii 50),
    status: (string-ascii 20),
    votes-for: uint,
    votes-against: uint,
    total-voters: uint,
    created-at: uint,
    updated-at: uint,
    distributed-at: uint
  }
)

(define-map member-contributions
  { member: principal }
  {
    total-contributed: uint,
    first-contribution: uint,
    last-contribution: uint,
    contribution-count: uint,
    reputation-score: uint
  }
)

(define-map request-votes
  { request-id: uint, voter: principal }
  {
    vote: bool,
    weight: uint,
    timestamp: uint
  }
)

(define-map fund-distributions
  { distribution-id: uint }
  {
    request-id: uint,
    recipient: principal,
    amount: uint,
    timestamp: uint,
    transaction-hash: (optional (buff 32))
  }
)

;; Data variables
(define-data-var next-request-id uint u1)
(define-data-var next-distribution-id uint u1)
(define-data-var total-fund-balance uint u0)
(define-data-var total-contributions uint u0)
(define-data-var total-distributed uint u0)
(define-data-var active-members uint u0)
(define-data-var approval-threshold uint u6000) ;; 60% approval needed

;; Public functions

;; Contribute to emergency fund
(define-public (contribute-to-fund (amount uint))
  (begin
    (asserts! (>= amount MIN-CONTRIBUTION) ERR-INVALID-AMOUNT)
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    
    ;; Update member contribution record
    (let ((existing-contribution (default-to 
                                   { total-contributed: u0, first-contribution: u0, 
                                     last-contribution: u0, contribution-count: u0, reputation-score: u100 }
                                   (map-get? member-contributions { member: tx-sender }))))
      (map-set member-contributions
        { member: tx-sender }
        {
          total-contributed: (+ (get total-contributed existing-contribution) amount),
          first-contribution: (if (is-eq (get first-contribution existing-contribution) u0) 
                                 stacks-block-height 
                                 (get first-contribution existing-contribution)),
          last-contribution: stacks-block-height,
          contribution-count: (+ (get contribution-count existing-contribution) u1),
          reputation-score: (if (< (+ (get reputation-score existing-contribution) (/ amount u10000)) u1000)
                               (+ (get reputation-score existing-contribution) (/ amount u10000))
                               u1000) ;; Increase reputation based on contribution, max 1000
        })
      
      ;; Update global fund state
      (var-set total-fund-balance (+ (var-get total-fund-balance) amount))
      (var-set total-contributions (+ (var-get total-contributions) amount))
      
      ;; Track new member
      (if (is-eq (get contribution-count existing-contribution) u0)
        (var-set active-members (+ (var-get active-members) u1))
        true
      )
    )
    (ok amount)
  )
)

;; Submit emergency request
(define-public (submit-emergency-request 
  (amount uint) 
  (description (string-ascii 500)) 
  (category (string-ascii 50)))
  (let ((request-id (var-get next-request-id)))
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (asserts! (<= amount MAX-REQUEST-AMOUNT) ERR-INVALID-AMOUNT)
    (asserts! (is-some (map-get? member-contributions { member: tx-sender })) ERR-NOT-MEMBER)
    
    (map-set emergency-requests
      { request-id: request-id }
      {
        requester: tx-sender,
        amount: amount,
        description: description,
        category: category,
        status: STATUS-PENDING,
        votes-for: u0,
        votes-against: u0,
        total-voters: u0,
        created-at: stacks-block-height,
        updated-at: stacks-block-height,
        distributed-at: u0
      })
    
    (var-set next-request-id (+ request-id u1))
    (ok request-id)
  )
)

;; Vote on emergency request
(define-public (vote-on-request (request-id uint) (vote bool))
  (let (
    (request (unwrap! (map-get? emergency-requests { request-id: request-id }) ERR-REQUEST-NOT-FOUND))
    (voter-contribution (unwrap! (map-get? member-contributions { member: tx-sender }) ERR-NOT-MEMBER))
    (existing-vote (map-get? request-votes { request-id: request-id, voter: tx-sender }))
  )
    (asserts! (is-none existing-vote) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status request) STATUS-PENDING) ERR-REQUEST-ALREADY-PROCESSED)
    
    ;; Calculate vote weight based on contribution and reputation
    (let (
      (vote-weight (+ (/ (get total-contributed voter-contribution) u100000)
                      (/ (get reputation-score voter-contribution) u100)))
    )
      ;; Record the vote
      (map-set request-votes
        { request-id: request-id, voter: tx-sender }
        {
          vote: vote,
          weight: vote-weight,
          timestamp: stacks-block-height
        })
      
      ;; Update request vote counts
      (map-set emergency-requests
        { request-id: request-id }
        (merge request {
          votes-for: (if vote (+ (get votes-for request) vote-weight) (get votes-for request)),
          votes-against: (if vote (get votes-against request) (+ (get votes-against request) vote-weight)),
          total-voters: (+ (get total-voters request) u1),
          updated-at: stacks-block-height
        }))
      
      ;; Check if request should be automatically processed
      (try! (auto-process-request request-id))
      (ok vote-weight)
    )
  )
)

;; Distribute approved funds
(define-public (distribute-funds (request-id uint))
  (let ((request (unwrap! (map-get? emergency-requests { request-id: request-id }) ERR-REQUEST-NOT-FOUND)))
    (asserts! (is-eq (get status request) STATUS-APPROVED) ERR-INVALID-STATUS)
    (asserts! (>= (var-get total-fund-balance) (get amount request)) ERR-INSUFFICIENT-FUNDS)
    
    ;; Transfer funds to requester
    (try! (as-contract (stx-transfer? (get amount request) tx-sender (get requester request))))
    
    ;; Record distribution
    (let ((distribution-id (var-get next-distribution-id)))
      (map-set fund-distributions
        { distribution-id: distribution-id }
        {
          request-id: request-id,
          recipient: (get requester request),
          amount: (get amount request),
          timestamp: stacks-block-height,
          transaction-hash: none
        })
      
      (var-set next-distribution-id (+ distribution-id u1))
    )
    
    ;; Update request status and global state
    (map-set emergency-requests
      { request-id: request-id }
      (merge request {
        status: STATUS-DISTRIBUTED,
        distributed-at: stacks-block-height,
        updated-at: stacks-block-height
      }))
    
    (var-set total-fund-balance (- (var-get total-fund-balance) (get amount request)))
    (var-set total-distributed (+ (var-get total-distributed) (get amount request)))
    
    (ok (get amount request))
  )
)

;; Update approval threshold (only contract owner)
(define-public (update-approval-threshold (new-threshold uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (and (> new-threshold u0) (<= new-threshold u10000)) ERR-INVALID-AMOUNT)
    (var-set approval-threshold new-threshold)
    (ok new-threshold)
  )
)

;; Read-only functions

(define-read-only (get-emergency-request (request-id uint))
  (map-get? emergency-requests { request-id: request-id })
)

(define-read-only (get-member-contribution (member principal))
  (map-get? member-contributions { member: member })
)

(define-read-only (get-request-vote (request-id uint) (voter principal))
  (map-get? request-votes { request-id: request-id, voter: voter })
)

(define-read-only (get-distribution (distribution-id uint))
  (map-get? fund-distributions { distribution-id: distribution-id })
)

(define-read-only (get-fund-stats)
  {
    total-balance: (var-get total-fund-balance),
    total-contributions: (var-get total-contributions),
    total-distributed: (var-get total-distributed),
    active-members: (var-get active-members),
    approval-threshold: (var-get approval-threshold),
    next-request-id: (var-get next-request-id)
  }
)

(define-read-only (get-member-voting-weight (member principal))
  (match (map-get? member-contributions { member: member })
    contribution
    (+ (/ (get total-contributed contribution) u100000)
       (/ (get reputation-score contribution) u100))
    u0
  )
)

;; Private functions

(define-private (auto-process-request (request-id uint))
  (let ((request (unwrap! (map-get? emergency-requests { request-id: request-id }) ERR-REQUEST-NOT-FOUND)))
    (if (and (> (get total-voters request) u2) ;; Require at least 3 voters
             (> (+ (get votes-for request) (get votes-against request)) u0))
      (let (
        (total-votes (+ (get votes-for request) (get votes-against request)))
        (approval-percentage (/ (* (get votes-for request) u10000) total-votes))
      )
        (if (>= approval-percentage (var-get approval-threshold))
          (begin
            (map-set emergency-requests
              { request-id: request-id }
              (merge request {
                status: STATUS-APPROVED,
                updated-at: stacks-block-height
              }))
            (ok true)
          )
          (if (< approval-percentage (- u10000 (var-get approval-threshold)))
            (begin
              (map-set emergency-requests
                { request-id: request-id }
                (merge request {
                  status: STATUS-REJECTED,
                  updated-at: stacks-block-height
                }))
              (ok false)
            )
            (ok false) ;; Still pending
          )
        )
      )
      (ok false) ;; Not enough votes yet
    )
  )
)
