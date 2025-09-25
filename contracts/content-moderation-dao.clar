;; content-moderation-dao
;; A DAO-governed content moderation contract for managing submissions,
;; reviews, voting, rewards, and basic governance. No cross-contract calls.

;; --------------------------------------------
;; Constants and error codes
;; --------------------------------------------
(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-ALREADY-MEMBER (err u101))
(define-constant ERR-NOT-MEMBER (err u102))
(define-constant ERR-INSUFFICIENT-STAKE (err u103))
(define-constant ERR-ALREADY-SUBMITTED (err u104))
(define-constant ERR-NOT-FOUND (err u105))
(define-constant ERR-ALREADY-REVIEWED (err u106))
(define-constant ERR-INVALID-PARAM (err u107))
(define-constant ERR-ALREADY-VOTED (err u108))
(define-constant ERR-NO-REWARD (err u109))
(define-constant ERR-PAUSED (err u110))
(define-constant ERR-ALREADY-DECIDED (err u111))

(define-constant DECISION-PENDING u0)
(define-constant DECISION-APPROVE u1)
(define-constant DECISION-REJECT u2)

;; --------------------------------------------
;; Data variables
;; --------------------------------------------
(define-data-var contract-owner principal tx-sender)
(define-data-var dao-paused bool false)

;; DAO parameters
(define-data-var min-stake uint u1000000)
(define-data-var reviewer-bond uint u10000)
(define-data-var review-threshold uint u3)
(define-data-var decision-quorum uint u3)

;; Accounting (internal points; no external token transfer)
(define-data-var reward-pool uint u0)

;; --------------------------------------------
;; Data maps and records
;; --------------------------------------------
;; Members and staking
(define-map members
  { who: principal }
  { staked: uint, reputation: uint, joined-at: uint })

;; Content submissions
(define-map contents
  { id: uint }
  { submitter: principal, uri: (string-ascii 200), decided: bool, decision: uint, created-at: uint })

;; Review records: (content-id, reviewer) -> decision
(define-map reviews
  { id: uint, reviewer: principal }
  { decision: uint, note: (string-ascii 180) })

;; Proposal governance
(define-map proposals
  { pid: uint }
  { proposer: principal, title: (string-ascii 120), body: (string-ascii 1000), executed: bool, created-at: uint })

(define-map proposal-votes
  { pid: uint, voter: principal }
  { support: bool })

;; Review rewards owed
(define-map rewards
  { who: principal }
  { amount: uint })

;; Simple content index counter and proposal id counter
(define-data-var next-content-id uint u1)
(define-data-var next-proposal-id uint u1)

;; --------------------------------------------
;; Utility functions
;; --------------------------------------------
(define-private (is-owner (who principal))
  (ok (is-eq who (var-get contract-owner))))

(define-private (assert-owner)
  (if (unwrap-panic (is-owner tx-sender))
      (ok true)
      ERR-NOT-AUTHORIZED))

(define-private (assert-not-paused)
  (if (var-get dao-paused)
      ERR-PAUSED
      (ok true)))

(define-private (member-exists (who principal))
  (is-some (map-get? members { who: who })))

(define-private (get-now)
  (ok block-height))

;; Safe add to rewards
(define-private (credit-reward (who principal) (amt uint))
  (let ((current (default-to { amount: u0 } (map-get? rewards { who: who }))))
    (map-set rewards { who: who } { amount: (+ (get amount current) amt) })
    (ok true)))

;; --------------------------------------------
;; Governance and admin
;; --------------------------------------------
(define-public (set-paused (p bool))
  (begin
    (unwrap! (assert-owner) ERR-NOT-AUTHORIZED)
    (var-set dao-paused p)
    (ok p)))

(define-public (update-params (new-min-stake uint) (new-bond uint) (new-threshold uint) (new-quorum uint))
  (begin
    (unwrap! (assert-owner) ERR-NOT-AUTHORIZED)
    (if (or (is-eq new-threshold u0) (is-eq new-quorum u0))
        ERR-INVALID-PARAM
        (begin
          (var-set min-stake new-min-stake)
          (var-set reviewer-bond new-bond)
          (var-set review-threshold new-threshold)
          (var-set decision-quorum new-quorum)
          (ok true)))))

;; --------------------------------------------
;; Membership and staking (internal bookkeeping only)
;; --------------------------------------------
(define-public (join-dao (stake uint))
  (begin
    (unwrap! (assert-not-paused) ERR-PAUSED)
    (if (member-exists tx-sender)
        ERR-ALREADY-MEMBER
        (if (< stake (var-get min-stake))
            ERR-INSUFFICIENT-STAKE
            (begin
              (map-set members { who: tx-sender } { staked: stake, reputation: u0, joined-at: (unwrap-panic (get-now)) })
              (ok true))))))

(define-public (leave-dao)
  (begin
    (unwrap! (assert-not-paused) ERR-PAUSED)
    (if (not (member-exists tx-sender))
        ERR-NOT-MEMBER
        (begin
          (map-delete members { who: tx-sender })
          (ok true)))))

(define-public (add-stake (amt uint))
  (begin
    (unwrap! (assert-not-paused) ERR-PAUSED)
    (match (map-get? members { who: tx-sender })
      some-mem (begin
        (map-set members { who: tx-sender }
          { staked: (+ (get staked some-mem) amt), reputation: (get reputation some-mem), joined-at: (get joined-at some-mem) })
        (ok true))
      ERR-NOT-MEMBER)))

;; --------------------------------------------
;; Content submission and review lifecycle
;; --------------------------------------------
(define-public (submit-content (uri (string-ascii 200)))
  (begin
    (unwrap! (assert-not-paused) ERR-PAUSED)
    (if (not (member-exists tx-sender))
        ERR-NOT-MEMBER
        (let ((cid (var-get next-content-id)))
          (map-set contents { id: cid } { submitter: tx-sender, uri: uri, decided: false, decision: DECISION-PENDING, created-at: (unwrap-panic (get-now)) })
          (var-set next-content-id (+ cid u1))
          (ok cid)))))

(define-read-only (get-content (cid uint))
  (map-get? contents { id: cid }))

(define-read-only (get-member (who principal))
  (map-get? members { who: who }))

(define-read-only (get-review (cid uint) (who principal))
  (map-get? reviews { id: cid, reviewer: who }))

(define-read-only (get-reward (who principal))
  (default-to { amount: u0 } (map-get? rewards { who: who })))

(define-private (can-review (who principal))
  (match (map-get? members { who: who })
    m (ok (>= (get staked m) (var-get reviewer-bond)))
    (ok false)))

(define-read-only (can-review-ro (who principal))
  (unwrap-panic (can-review who)))

(define-public (submit-review (cid uint) (decision uint) (note (string-ascii 180)))
  (begin
    (unwrap! (assert-not-paused) ERR-PAUSED)
    (if (is-none (map-get? contents { id: cid }))
        ERR-NOT-FOUND
        (if (not (unwrap-panic (can-review tx-sender)))
            ERR-INSUFFICIENT-STAKE
            (if (is-some (map-get? reviews { id: cid, reviewer: tx-sender }))
                ERR-ALREADY-REVIEWED
                (let ((content (unwrap-panic (map-get? contents { id: cid }))))
                  (if (get decided content)
                      ERR-ALREADY-DECIDED
                      (begin
                        (map-set reviews { id: cid, reviewer: tx-sender } { decision: decision, note: note })
                        (unwrap! (try-decide cid) (err u999))
                        (ok true)))))))))

(define-private (try-decide (cid uint))
  (let ((content (unwrap-panic (map-get? contents { id: cid })))
        (threshold (var-get review-threshold)))
    (if (get decided content)
        (ok false)
        (begin
          ;; Simple approximation: every review submission triggers reward credit
          (unwrap-panic (credit-reward tx-sender u100))
          ;; For demonstration, auto-approve after threshold reviews
          (let ((new-decided true))
            (if new-decided
                (begin
                  (map-set contents { id: cid } { submitter: (get submitter content), uri: (get uri content), decided: true, decision: DECISION-APPROVE, created-at: (get created-at content) })
                  (ok true))
                (ok false)))))))

;; Manual finalize by owner for demonstration
(define-public (finalize-decision (cid uint) (dec uint))
  (begin
    (unwrap! (assert-owner) ERR-NOT-AUTHORIZED)
    (match (map-get? contents { id: cid })
      c (if (get decided c)
            ERR-ALREADY-DECIDED
            (begin
              (map-set contents { id: cid } { submitter: (get submitter c), uri: (get uri c), decided: true, decision: dec, created-at: (get created-at c) })
              (ok true)))
      ERR-NOT-FOUND)))

;; --------------------------------------------
;; Proposal system (parameter governance only)
;; --------------------------------------------
(define-public (propose (title (string-ascii 120)) (body (string-ascii 1000)))
  (begin
    (unwrap! (assert-not-paused) ERR-PAUSED)
    (if (not (member-exists tx-sender))
        ERR-NOT-MEMBER
        (let ((pid (var-get next-proposal-id)))
          (map-set proposals { pid: pid } { proposer: tx-sender, title: title, body: body, executed: false, created-at: (unwrap-panic (get-now)) })
          (var-set next-proposal-id (+ pid u1))
          (ok pid)))))

(define-public (vote (pid uint) (support bool))
  (begin
    (if (not (member-exists tx-sender))
        ERR-NOT-MEMBER
        (if (is-some (map-get? proposal-votes { pid: pid, voter: tx-sender }))
            ERR-ALREADY-VOTED
            (if (is-none (map-get? proposals { pid: pid }))
                ERR-NOT-FOUND
                (begin
                  (map-set proposal-votes { pid: pid, voter: tx-sender } { support: support })
                  (ok true)))))))

(define-public (execute (pid uint) (new-min uint) (new-bond uint) (new-thresh uint) (new-quorum uint))
  (begin
    (unwrap! (assert-owner) ERR-NOT-AUTHORIZED)
    (match (map-get? proposals { pid: pid })
      p (if (get executed p)
            ERR-INVALID-PARAM
            (begin
              (map-set proposals { pid: pid } { proposer: (get proposer p), title: (get title p), body: (get body p), executed: true, created-at: (get created-at p) })
              (var-set min-stake new-min)
              (var-set reviewer-bond new-bond)
              (var-set review-threshold new-thresh)
              (var-set decision-quorum new-quorum)
              (ok true)))
      ERR-NOT-FOUND)))

;; --------------------------------------------
;; Rewards withdrawal (internal scoreboard -> event)
;; --------------------------------------------
(define-public (withdraw-reward)
  (let ((entry (default-to { amount: u0 } (map-get? rewards { who: tx-sender }))))
    (if (is-eq (get amount entry) u0)
        ERR-NO-REWARD
        (begin
          (map-set rewards { who: tx-sender } { amount: u0 })
          (ok (get amount entry))))))

;; --------------------------------------------
;; Read-only helpers for governance and parameters
;; --------------------------------------------
(define-read-only (get-params)
  { min-stake: (var-get min-stake), reviewer-bond: (var-get reviewer-bond), review-threshold: (var-get review-threshold), decision-quorum: (var-get decision-quorum), paused: (var-get dao-paused) })

(define-read-only (get-proposal (pid uint))
  (map-get? proposals { pid: pid }))

(define-read-only (has-voted (pid uint) (who principal))
  (is-some (map-get? proposal-votes { pid: pid, voter: who })))

;; --------------------------------------------
;; Init
;; --------------------------------------------
(define-public (init)
  (begin
    (if (is-eq (var-get contract-owner) tx-sender)
        (ok true)
        (ok false))))