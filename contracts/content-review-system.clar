;; content-review-system
;; Advanced content review management contract with reputation tracking,
;; moderation queues, and quality assurance mechanisms

;; --------------------------------------------
;; Constants and Error Codes
;; --------------------------------------------
(define-constant ERR-NOT-AUTHORIZED (err u200))
(define-constant ERR-ALREADY-REVIEWED (err u201))
(define-constant ERR-NOT-REVIEWER (err u202))
(define-constant ERR-INSUFFICIENT-REP (err u203))
(define-constant ERR-CONTENT-NOT-FOUND (err u204))
(define-constant ERR-INVALID-STATUS (err u205))
(define-constant ERR-QUEUE-FULL (err u206))
(define-constant ERR-ALREADY-APPEALED (err u207))
(define-constant ERR-INVALID-CATEGORY (err u208))
(define-constant ERR-TIMEOUT (err u209))
(define-constant ERR-SLASHED (err u210))

;; Review statuses
(define-constant STATUS-PENDING u0)
(define-constant STATUS-APPROVED u1)
(define-constant STATUS-REJECTED u2)
(define-constant STATUS-APPEALED u3)
(define-constant STATUS-FLAGGED u4)

;; Content categories
(define-constant CATEGORY-TEXT u1)
(define-constant CATEGORY-IMAGE u2)
(define-constant CATEGORY-VIDEO u3)
(define-constant CATEGORY-AUDIO u4)
(define-constant CATEGORY-OTHER u5)

;; Severity levels
(define-constant SEVERITY-LOW u1)
(define-constant SEVERITY-MEDIUM u2)
(define-constant SEVERITY-HIGH u3)
(define-constant SEVERITY-CRITICAL u4)

;; Reviewer tiers based on reputation
(define-constant TIER-BRONZE u1)
(define-constant TIER-SILVER u2)
(define-constant TIER-GOLD u3)
(define-constant TIER-PLATINUM u4)

;; --------------------------------------------
;; Data Variables
;; --------------------------------------------
(define-data-var contract-owner principal tx-sender)
(define-data-var system-paused bool false)
(define-data-var review-timeout uint u144)
(define-data-var max-queue-size uint u1000)
(define-data-var base-reward uint u100)

;; Review thresholds by tier
(define-data-var bronze-threshold uint u100)
(define-data-var silver-threshold uint u500)
(define-data-var gold-threshold uint u2000)
(define-data-var platinum-threshold uint u5000)

;; --------------------------------------------
;; Data Maps
;; --------------------------------------------
;; Reviewer profiles with reputation and statistics
(define-map reviewers
  { who: principal }
  { reputation: uint, reviews-completed: uint, accuracy-score: uint, tier: uint, slashed: bool, last-active: uint })

;; Content items awaiting review
(define-map review-queue
  { content-id: uint }
  { submitter: principal, content-hash: (string-ascii 64), category: uint, priority: uint, created-at: uint, assigned-to: (optional principal), deadline: uint })

;; Completed reviews with detailed feedback
(define-map completed-reviews
  { content-id: uint, reviewer: principal }
  { decision: uint, confidence: uint, reasoning: (string-ascii 500), severity: uint, tags: (list 10 (string-ascii 20)), timestamp: uint })

;; Appeals and escalations
(define-map appeals
  { content-id: uint }
  { appellant: principal, reason: (string-ascii 300), status: uint, filed-at: uint, resolved-by: (optional principal) })

;; Quality metrics for reviewers
(define-map quality-metrics
  { reviewer: principal }
  { consensus-rate: uint, false-positive-rate: uint, response-time-avg: uint, specializations: (list 5 uint) })

;; Reputation tracking events
(define-map reputation-history
  { reviewer: principal, event-id: uint }
  { change: int, reason: (string-ascii 100), timestamp: uint })

;; Content moderation policies
(define-map policies
  { policy-id: uint }
  { title: (string-ascii 100), description: (string-ascii 500), active: bool, created-by: principal, version: uint })

;; --------------------------------------------
;; Counters and Indices
;; --------------------------------------------
(define-data-var next-content-id uint u1)
(define-data-var next-event-id uint u1)
(define-data-var next-policy-id uint u1)
(define-data-var queue-size uint u0)

;; --------------------------------------------
;; Utility Functions
;; --------------------------------------------
(define-private (is-owner)
  (is-eq tx-sender (var-get contract-owner)))

(define-private (assert-owner)
  (if (is-owner)
      (ok true)
      ERR-NOT-AUTHORIZED))

(define-private (assert-not-paused)
  (if (var-get system-paused)
      ERR-NOT-AUTHORIZED
      (ok true)))

(define-private (get-current-block)
  block-height)

(define-private (calculate-tier (reputation uint))
  (if (>= reputation (var-get platinum-threshold))
      TIER-PLATINUM
      (if (>= reputation (var-get gold-threshold))
          TIER-GOLD
          (if (>= reputation (var-get silver-threshold))
              TIER-SILVER
              TIER-BRONZE))))

;; --------------------------------------------
;; Reviewer Management
;; --------------------------------------------
(define-public (register-reviewer)
  (begin
    (unwrap! (assert-not-paused) ERR-NOT-AUTHORIZED)
    (if (is-some (map-get? reviewers { who: tx-sender }))
        ERR-ALREADY-REVIEWED
        (begin
          (map-set reviewers { who: tx-sender }
            { reputation: u0, reviews-completed: u0, accuracy-score: u100, tier: TIER-BRONZE, slashed: false, last-active: (get-current-block) })
          (map-set quality-metrics { reviewer: tx-sender }
            { consensus-rate: u100, false-positive-rate: u0, response-time-avg: u0, specializations: (list) })
          (ok true)))))

(define-public (update-reviewer-specialization (specializations (list 5 uint)))
  (begin
    (unwrap! (assert-not-paused) ERR-NOT-AUTHORIZED)
    (match (map-get? reviewers { who: tx-sender })
      reviewer-data
        (begin
          (match (map-get? quality-metrics { reviewer: tx-sender })
            metrics
              (begin
                (map-set quality-metrics { reviewer: tx-sender }
                  { consensus-rate: (get consensus-rate metrics),
                    false-positive-rate: (get false-positive-rate metrics),
                    response-time-avg: (get response-time-avg metrics),
                    specializations: specializations })
                (ok true))
            ERR-NOT-REVIEWER))
      ERR-NOT-REVIEWER)))

(define-read-only (get-reviewer (who principal))
  (map-get? reviewers { who: who }))

(define-read-only (get-reviewer-metrics (who principal))
  (map-get? quality-metrics { reviewer: who }))

;; --------------------------------------------
;; Content Submission and Queue Management
;; --------------------------------------------
(define-public (submit-for-review (content-hash (string-ascii 64)) (category uint) (priority uint))
  (begin
    (unwrap! (assert-not-paused) ERR-NOT-AUTHORIZED)
    (if (>= (var-get queue-size) (var-get max-queue-size))
        ERR-QUEUE-FULL
        (if (or (< category u1) (> category u5))
            ERR-INVALID-CATEGORY
            (let ((content-id (var-get next-content-id))
                  (deadline (+ (get-current-block) (var-get review-timeout))))
              (map-set review-queue { content-id: content-id }
                { submitter: tx-sender, content-hash: content-hash, category: category, priority: priority, created-at: (get-current-block), assigned-to: none, deadline: deadline })
              (var-set next-content-id (+ content-id u1))
              (var-set queue-size (+ (var-get queue-size) u1))
              (ok content-id))))))

(define-public (assign-review (content-id uint))
  (begin
    (unwrap! (assert-not-paused) ERR-NOT-AUTHORIZED)
    (match (map-get? reviewers { who: tx-sender })
      reviewer-data
        (if (get slashed reviewer-data)
            ERR-NOT-AUTHORIZED
            (match (map-get? review-queue { content-id: content-id })
              queue-item
                (if (is-some (get assigned-to queue-item))
                    ERR-ALREADY-REVIEWED
                    (begin
                      (map-set review-queue { content-id: content-id }
                        { submitter: (get submitter queue-item),
                          content-hash: (get content-hash queue-item),
                          category: (get category queue-item),
                          priority: (get priority queue-item),
                          created-at: (get created-at queue-item),
                          assigned-to: (some tx-sender),
                          deadline: (get deadline queue-item) })
                      (map-set reviewers { who: tx-sender }
                        { reputation: (get reputation reviewer-data),
                          reviews-completed: (get reviews-completed reviewer-data),
                          accuracy-score: (get accuracy-score reviewer-data),
                          tier: (get tier reviewer-data),
                          slashed: (get slashed reviewer-data),
                          last-active: (get-current-block) })
                      (ok true)))
              ERR-CONTENT-NOT-FOUND))
      ERR-NOT-REVIEWER)))

;; --------------------------------------------
;; Review Submission and Processing
;; --------------------------------------------
(define-public (submit-review (content-id uint) (decision uint) (confidence uint) (reasoning (string-ascii 500)) (severity uint) (tags (list 10 (string-ascii 20))))
  (begin
    (unwrap! (assert-not-paused) ERR-NOT-AUTHORIZED)
    (match (map-get? reviewers { who: tx-sender })
      reviewer-data
        (if (get slashed reviewer-data)
            ERR-NOT-AUTHORIZED
            (match (map-get? review-queue { content-id: content-id })
              queue-item
                (if (not (is-eq (unwrap-panic (get assigned-to queue-item)) tx-sender))
                    ERR-NOT-AUTHORIZED
                    (if (is-some (map-get? completed-reviews { content-id: content-id, reviewer: tx-sender }))
                        ERR-ALREADY-REVIEWED
                        (if (or (< decision STATUS-PENDING) (> decision STATUS-FLAGGED))
                            ERR-INVALID-STATUS
                            (begin
                              (map-set completed-reviews { content-id: content-id, reviewer: tx-sender }
                                { decision: decision, confidence: confidence, reasoning: reasoning, severity: severity, tags: tags, timestamp: (get-current-block) })
                              (unwrap! (process-review-completion content-id) (err u999))
                              (ok true)))))
              ERR-CONTENT-NOT-FOUND))
      ERR-NOT-REVIEWER)))

(define-private (process-review-completion (content-id uint))
  (match (map-get? reviewers { who: tx-sender })
    reviewer-data
      (let ((new-reviews (+ (get reviews-completed reviewer-data) u1))
            (rep-bonus (calculate-review-bonus content-id))
            (new-rep (+ (get reputation reviewer-data) rep-bonus))
            (new-tier (calculate-tier new-rep)))
        (map-set reviewers { who: tx-sender }
          { reputation: new-rep,
            reviews-completed: new-reviews,
            accuracy-score: (get accuracy-score reviewer-data),
            tier: new-tier,
            slashed: (get slashed reviewer-data),
            last-active: (get-current-block) })
        ;; Remove from queue
        (map-delete review-queue { content-id: content-id })
        (var-set queue-size (if (> (var-get queue-size) u0) (- (var-get queue-size) u1) u0))
        ;; Record reputation event
        (let ((event-id (var-get next-event-id)))
          (map-set reputation-history { reviewer: tx-sender, event-id: event-id }
            { change: (to-int rep-bonus), reason: "Review completion", timestamp: (get-current-block) })
          (var-set next-event-id (+ event-id u1)))
        (ok true))
    ERR-NOT-REVIEWER))

(define-private (calculate-review-bonus (content-id uint))
  (match (map-get? review-queue { content-id: content-id })
    queue-item
      (let ((base (var-get base-reward))
            (priority-mult (get priority queue-item))
            (timeliness-bonus (if (< (get-current-block) (get deadline queue-item)) u50 u0)))
        (+ base (* priority-mult u25) timeliness-bonus))
    u0))

;; --------------------------------------------
;; Appeals and Escalation
;; --------------------------------------------
(define-public (file-appeal (content-id uint) (reason (string-ascii 300)))
  (begin
    (unwrap! (assert-not-paused) ERR-NOT-AUTHORIZED)
    (if (is-some (map-get? appeals { content-id: content-id }))
        ERR-ALREADY-APPEALED
        (if (is-none (map-get? completed-reviews { content-id: content-id, reviewer: tx-sender }))
            ERR-CONTENT-NOT-FOUND
            (begin
              (map-set appeals { content-id: content-id }
                { appellant: tx-sender, reason: reason, status: STATUS-PENDING, filed-at: (get-current-block), resolved-by: none })
              (ok true))))))

(define-public (resolve-appeal (content-id uint) (final-decision uint))
  (begin
    (unwrap! (assert-owner) ERR-NOT-AUTHORIZED)
    (match (map-get? appeals { content-id: content-id })
      appeal-data
        (if (not (is-eq (get status appeal-data) STATUS-PENDING))
            ERR-INVALID-STATUS
            (begin
              (map-set appeals { content-id: content-id }
                { appellant: (get appellant appeal-data),
                  reason: (get reason appeal-data),
                  status: final-decision,
                  filed-at: (get filed-at appeal-data),
                  resolved-by: (some tx-sender) })
              (ok true)))
      ERR-CONTENT-NOT-FOUND)))

;; --------------------------------------------
;; Quality Assurance and Slashing
;; --------------------------------------------
(define-public (slash-reviewer (reviewer principal) (reason (string-ascii 100)))
  (begin
    (unwrap! (assert-owner) ERR-NOT-AUTHORIZED)
    (match (map-get? reviewers { who: reviewer })
      reviewer-data
        (if (get slashed reviewer-data)
            ERR-ALREADY-REVIEWED
            (let ((rep-penalty (/ (get reputation reviewer-data) u2)))
              (map-set reviewers { who: reviewer }
                { reputation: (- (get reputation reviewer-data) rep-penalty),
                  reviews-completed: (get reviews-completed reviewer-data),
                  accuracy-score: u0,
                  tier: TIER-BRONZE,
                  slashed: true,
                  last-active: (get last-active reviewer-data) })
              ;; Record slashing event
              (let ((event-id (var-get next-event-id)))
                (map-set reputation-history { reviewer: reviewer, event-id: event-id }
                  { change: (to-int (- u0 rep-penalty)), reason: reason, timestamp: (get-current-block) })
                (var-set next-event-id (+ event-id u1)))
              (ok true)))
      ERR-NOT-REVIEWER)))

(define-public (restore-reviewer (reviewer principal))
  (begin
    (unwrap! (assert-owner) ERR-NOT-AUTHORIZED)
    (match (map-get? reviewers { who: reviewer })
      reviewer-data
        (if (not (get slashed reviewer-data))
            ERR-INVALID-STATUS
            (begin
              (map-set reviewers { who: reviewer }
                { reputation: (get reputation reviewer-data),
                  reviews-completed: (get reviews-completed reviewer-data),
                  accuracy-score: u50,
                  tier: (calculate-tier (get reputation reviewer-data)),
                  slashed: false,
                  last-active: (get-current-block) })
              (ok true)))
      ERR-NOT-REVIEWER)))

;; --------------------------------------------
;; Policy Management
;; --------------------------------------------
(define-public (create-policy (title (string-ascii 100)) (description (string-ascii 500)))
  (begin
    (unwrap! (assert-owner) ERR-NOT-AUTHORIZED)
    (let ((policy-id (var-get next-policy-id)))
      (map-set policies { policy-id: policy-id }
        { title: title, description: description, active: true, created-by: tx-sender, version: u1 })
      (var-set next-policy-id (+ policy-id u1))
      (ok policy-id))))

(define-public (update-policy (policy-id uint) (title (string-ascii 100)) (description (string-ascii 500)))
  (begin
    (unwrap! (assert-owner) ERR-NOT-AUTHORIZED)
    (match (map-get? policies { policy-id: policy-id })
      policy-data
        (begin
          (map-set policies { policy-id: policy-id }
            { title: title,
              description: description,
              active: (get active policy-data),
              created-by: (get created-by policy-data),
              version: (+ (get version policy-data) u1) })
          (ok true))
      ERR-CONTENT-NOT-FOUND)))

;; --------------------------------------------
;; Administrative Functions
;; --------------------------------------------
(define-public (pause-system (paused bool))
  (begin
    (unwrap! (assert-owner) ERR-NOT-AUTHORIZED)
    (var-set system-paused paused)
    (ok paused)))

(define-public (update-thresholds (bronze uint) (silver uint) (gold uint) (platinum uint))
  (begin
    (unwrap! (assert-owner) ERR-NOT-AUTHORIZED)
    (var-set bronze-threshold bronze)
    (var-set silver-threshold silver)
    (var-set gold-threshold gold)
    (var-set platinum-threshold platinum)
    (ok true)))

;; --------------------------------------------
;; Read-Only Functions
;; --------------------------------------------
(define-read-only (get-queue-item (content-id uint))
  (map-get? review-queue { content-id: content-id }))

(define-read-only (get-completed-review (content-id uint) (reviewer principal))
  (map-get? completed-reviews { content-id: content-id, reviewer: reviewer }))

(define-read-only (get-appeal (content-id uint))
  (map-get? appeals { content-id: content-id }))

(define-read-only (get-policy (policy-id uint))
  (map-get? policies { policy-id: policy-id }))

(define-read-only (get-system-stats)
  { queue-size: (var-get queue-size),
    max-queue-size: (var-get max-queue-size),
    review-timeout: (var-get review-timeout),
    base-reward: (var-get base-reward),
    system-paused: (var-get system-paused) })

(define-read-only (get-reputation-event (reviewer principal) (event-id uint))
  (map-get? reputation-history { reviewer: reviewer, event-id: event-id }))