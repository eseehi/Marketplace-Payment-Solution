;; Marketplace Payment Solution
;; A comprehensive smart contract for handling marketplace transactions

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-invalid-amount (err u103))
(define-constant err-insufficient-balance (err u104))
(define-constant err-order-not-pending (err u105))
(define-constant err-order-already-completed (err u106))
(define-constant err-escrow-not-found (err u107))
(define-constant err-invalid-fee (err u108))
(define-constant err-invalid-timestamp (err u109))

;; Data Variables
(define-data-var platform-fee-percentage uint u250) ;; 2.5% (250 basis points)
(define-data-var next-order-id uint u1)
(define-data-var contract-paused bool false)
(define-data-var current-timestamp uint u0)
(define-data-var dispute-timeout-blocks uint u1008) ;; Default timeout period

;; Order status enum
(define-constant order-pending u1)
(define-constant order-confirmed u2)
(define-constant order-shipped u3)
(define-constant order-delivered u4)
(define-constant order-completed u5)
(define-constant order-cancelled u6)
(define-constant order-disputed u7)

;; Data Maps
(define-map orders 
    uint 
    {
        buyer: principal,
        seller: principal,
        amount: uint,
        platform-fee: uint,
        status: uint,
        created-at: uint,
        completed-at: (optional uint),
        product-id: (string-ascii 64),
        escrow-released: bool,
        last-updated: uint
    }
)

(define-map user-balances principal uint)

(define-map escrow-funds 
    uint 
    {
        amount: uint,
        released: bool,
        dispute-deadline: uint,
        created-timestamp: uint
    }
)

(define-map seller-ratings 
    principal 
    {
        total-rating: uint,
        rating-count: uint,
        completed-orders: uint
    }
)

(define-map dispute-cases 
    uint 
    {
        disputer: principal,
        reason: (string-ascii 256),
        created-at: uint,
        resolved: bool,
        resolution: (optional (string-ascii 256))
    }
)
;; Authorization Map
(define-map authorized-moderators principal bool)

;; Timestamp tracking for orders
(define-map order-timestamps uint uint)

;; Read-only functions
(define-read-only (get-order (order-id uint))
    (map-get? orders order-id)
)

(define-read-only (get-user-balance (user principal))
    (default-to u0 (map-get? user-balances user))
)

(define-read-only (get-platform-fee-percentage)
    (var-get platform-fee-percentage)
)

(define-read-only (get-next-order-id)
    (var-get next-order-id)
)

(define-read-only (get-seller-rating (seller principal))
    (map-get? seller-ratings seller)
)

(define-read-only (get-contract-status)
    {
        paused: (var-get contract-paused),
        platform-fee: (var-get platform-fee-percentage),
        total-orders: (- (var-get next-order-id) u1),
        current-timestamp: (var-get current-timestamp)
    }
)

(define-read-only (calculate-platform-fee (amount uint))
    (/ (* amount (var-get platform-fee-percentage)) u10000)
)

(define-read-only (get-escrow-info (order-id uint))
    (map-get? escrow-funds order-id)
)

(define-read-only (get-dispute-case (order-id uint))
    (map-get? dispute-cases order-id)
)

(define-read-only (is-moderator (user principal))
    (default-to false (map-get? authorized-moderators user))
)

(define-read-only (get-current-timestamp)
    (var-get current-timestamp)
)

(define-read-only (calculate-dispute-deadline (order-timestamp uint))
    (+ order-timestamp (var-get dispute-timeout-blocks))
)

;; Private functions
(define-private (is-contract-owner (user principal))
    (is-eq user contract-owner)
)

(define-private (is-order-participant (order-id uint) (user principal))
    (match (map-get? orders order-id)
        order (or (is-eq user (get buyer order)) 
                  (is-eq user (get seller order)))
        false
    )
)

(define-private (increment-timestamp)
    (let ((current (var-get current-timestamp)))
        (var-set current-timestamp (+ current u1))
        (+ current u1)
    )
)

(define-private (get-next-timestamp)
    (increment-timestamp)
)

;; Public functions

;; Update timestamp (can be called by anyone to advance time)
(define-public (update-timestamp)
    (let ((new-timestamp (increment-timestamp)))
        (ok new-timestamp)
    )
)

;; Set timestamp (owner only - for testing/administration)
(define-public (set-timestamp (timestamp uint))
    (begin
        (asserts! (is-contract-owner tx-sender) err-owner-only)
        (asserts! (>= timestamp (var-get current-timestamp)) err-invalid-timestamp)
        (var-set current-timestamp timestamp)
        (ok timestamp)
    )
)

;; Deposit funds to user balance
(define-public (deposit-funds (amount uint))
    (begin
        (asserts! (> amount u0) err-invalid-amount)
        (asserts! (not (var-get contract-paused)) err-unauthorized)
        (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
        (map-set user-balances tx-sender 
            (+ (get-user-balance tx-sender) amount))
        (ok amount)
    )
)

;; Withdraw funds from user balance
(define-public (withdraw-funds (amount uint))
    (let ((current-balance (get-user-balance tx-sender)))
        (asserts! (>= current-balance amount) err-insufficient-balance)
        (asserts! (> amount u0) err-invalid-amount)
        (try! (as-contract (stx-transfer? amount tx-sender tx-sender)))
        (map-set user-balances tx-sender (- current-balance amount))
        (ok amount)
    )
)

;; Create a new order
(define-public (create-order (seller principal) (amount uint) (product-id (string-ascii 64)))
    (let (
        (order-id (var-get next-order-id))
        (platform-fee (calculate-platform-fee amount))
        (total-amount (+ amount platform-fee))
        (buyer-balance (get-user-balance tx-sender))
        (order-timestamp (get-next-timestamp))
    )
        (asserts! (not (var-get contract-paused)) err-unauthorized)
        (asserts! (> amount u0) err-invalid-amount)
        (asserts! (not (is-eq tx-sender seller)) err-unauthorized)
        (asserts! (>= buyer-balance total-amount) err-insufficient-balance)
        
        ;; Deduct from buyer balance and place in escrow
        (map-set user-balances tx-sender (- buyer-balance total-amount))
        
        ;; Create order record
        (map-set orders order-id {
            buyer: tx-sender,
            seller: seller,
            amount: amount,
            platform-fee: platform-fee,
            status: order-pending,
            created-at: order-timestamp,
            completed-at: none,
            product-id: product-id,
            escrow-released: false,
            last-updated: order-timestamp
        })
        
        ;; Create escrow record
        (map-set escrow-funds order-id {
            amount: total-amount,
            released: false,
            dispute-deadline: (calculate-dispute-deadline order-timestamp),
            created-timestamp: order-timestamp
        })
        
        ;; Store order timestamp
        (map-set order-timestamps order-id order-timestamp)
        
        (var-set next-order-id (+ order-id u1))
        (ok order-id)
    )
)

;; Seller confirms order
(define-public (confirm-order (order-id uint))
    (let (
        (order (unwrap! (map-get? orders order-id) err-not-found))
        (current-time (get-next-timestamp))
    )
        (asserts! (is-eq tx-sender (get seller order)) err-unauthorized)
        (asserts! (is-eq (get status order) order-pending) err-order-not-pending)
        
        (map-set orders order-id (merge order {
            status: order-confirmed,
            last-updated: current-time
        }))
        (ok true)
    )
)

;; Seller marks order as shipped
(define-public (mark-shipped (order-id uint))
    (let (
        (order (unwrap! (map-get? orders order-id) err-not-found))
        (current-time (get-next-timestamp))
    )
        (asserts! (is-eq tx-sender (get seller order)) err-unauthorized)
        (asserts! (is-eq (get status order) order-confirmed) err-order-not-pending)
        
        (map-set orders order-id (merge order {
            status: order-shipped,
            last-updated: current-time
        }))
        (ok true)
    )
)

;; Buyer marks order as delivered
(define-public (mark-delivered (order-id uint))
    (let (
        (order (unwrap! (map-get? orders order-id) err-not-found))
        (current-time (get-next-timestamp))
    )
        (asserts! (is-eq tx-sender (get buyer order)) err-unauthorized)
        (asserts! (is-eq (get status order) order-shipped) err-order-not-pending)
        
        (map-set orders order-id (merge order {
            status: order-delivered,
            last-updated: current-time
        }))
        (ok true)
    )
)

;; Complete order and release escrow
(define-public (complete-order (order-id uint) (rating uint))
    (let (
        (order (unwrap! (map-get? orders order-id) err-not-found))
        (escrow (unwrap! (map-get? escrow-funds order-id) err-escrow-not-found))
        (seller (get seller order))
        (amount (get amount order))
        (platform-fee (get platform-fee order))
        (completion-time (get-next-timestamp))
    )
        (asserts! (is-eq tx-sender (get buyer order)) err-unauthorized)
        (asserts! (is-eq (get status order) order-delivered) err-order-not-pending)
        (asserts! (not (get released escrow)) err-order-already-completed)
        (asserts! (<= rating u5) err-invalid-amount) ;; Rating 1-5
        (asserts! (>= rating u1) err-invalid-amount) ;; Rating 1-5
        
        ;; Release funds to seller
        (map-set user-balances seller 
            (+ (get-user-balance seller) amount))
        
        ;; Platform fee goes to contract owner
        (map-set user-balances contract-owner 
            (+ (get-user-balance contract-owner) platform-fee))
        
        ;; Update order status
        (map-set orders order-id (merge order {
            status: order-completed,
            completed-at: (some completion-time),
            escrow-released: true,
            last-updated: completion-time
        }))
        
        ;; Mark escrow as released
        (map-set escrow-funds order-id (merge escrow {released: true}))
        
        ;; Update seller rating
        (let ((current-rating (default-to {total-rating: u0, rating-count: u0, completed-orders: u0} 
                                        (map-get? seller-ratings seller))))
            (map-set seller-ratings seller {
                total-rating: (+ (get total-rating current-rating) rating),
                rating-count: (+ (get rating-count current-rating) u1),
                completed-orders: (+ (get completed-orders current-rating) u1)
            })
        )
        
        (ok true)
    )
)

;; Cancel order (only if pending)
(define-public (cancel-order (order-id uint))
    (let (
        (order (unwrap! (map-get? orders order-id) err-not-found))
        (escrow (unwrap! (map-get? escrow-funds order-id) err-escrow-not-found))
        (buyer (get buyer order))
        (total-amount (get amount escrow))
        (cancellation-time (get-next-timestamp))
    )
        (asserts! (or (is-eq tx-sender (get buyer order)) 
                     (is-eq tx-sender (get seller order))) err-unauthorized)
        (asserts! (is-eq (get status order) order-pending) err-order-not-pending)
        (asserts! (not (get released escrow)) err-order-already-completed)
        
        ;; Refund buyer
        (map-set user-balances buyer 
            (+ (get-user-balance buyer) total-amount))
        
        ;; Update order status
        (map-set orders order-id (merge order {
            status: order-cancelled,
            completed-at: (some cancellation-time),
            last-updated: cancellation-time
        }))
        
        ;; Mark escrow as released
        (map-set escrow-funds order-id (merge escrow {released: true}))
        
        (ok true)
    )
)

;; Create dispute
(define-public (create-dispute (order-id uint) (reason (string-ascii 256)))
    (let (
        (order (unwrap! (map-get? orders order-id) err-not-found))
        (dispute-time (get-next-timestamp))
    )
        (asserts! (is-order-participant order-id tx-sender) err-unauthorized)
        (asserts! (< (get status order) order-completed) err-order-already-completed)
        
        (map-set orders order-id (merge order {
            status: order-disputed,
            last-updated: dispute-time
        }))
        (map-set dispute-cases order-id {
            disputer: tx-sender,
            reason: reason,
            created-at: dispute-time,
            resolved: false,
            resolution: none
        })
        
        (ok true)
    )
)

;; Resolve dispute (moderator only)
(define-public (resolve-dispute (order-id uint) (favor-buyer bool) (resolution (string-ascii 256)))
    (let (
        (order (unwrap! (map-get? orders order-id) err-not-found))
        (escrow (unwrap! (map-get? escrow-funds order-id) err-escrow-not-found))
        (dispute (unwrap! (map-get? dispute-cases order-id) err-not-found))
        (buyer (get buyer order))
        (seller (get seller order))
        (amount (get amount order))
        (platform-fee (get platform-fee order))
        (total-amount (get amount escrow))
        (resolution-time (get-next-timestamp))
    )
        (asserts! (or (is-contract-owner tx-sender) (is-moderator tx-sender)) err-unauthorized)
        (asserts! (is-eq (get status order) order-disputed) err-order-not-pending)
        (asserts! (not (get resolved dispute)) err-order-already-completed)
        
        (if favor-buyer
            ;; Refund to buyer
            (map-set user-balances buyer (+ (get-user-balance buyer) total-amount))
            ;; Pay seller (minus platform fee)
            (begin
                (map-set user-balances seller (+ (get-user-balance seller) amount))
                (map-set user-balances contract-owner (+ (get-user-balance contract-owner) platform-fee))
            )
        )
        
        ;; Update dispute and order
        (map-set dispute-cases order-id (merge dispute {
            resolved: true,
            resolution: (some resolution)
        }))
        
        (map-set orders order-id (merge order {
            status: order-completed,
            completed-at: (some resolution-time),
            escrow-released: true,
            last-updated: resolution-time
        }))
        
        (map-set escrow-funds order-id (merge escrow {released: true}))
        
        (ok true)
    )
)

;; Auto-release escrow after dispute deadline
(define-public (auto-release-escrow (order-id uint))
    (let (
        (order (unwrap! (map-get? orders order-id) err-not-found))
        (escrow (unwrap! (map-get? escrow-funds order-id) err-escrow-not-found))
        (seller (get seller order))
        (amount (get amount order))
        (platform-fee (get platform-fee order))
        (current-time (var-get current-timestamp))
        (release-time (get-next-timestamp))
    )
        (asserts! (not (get released escrow)) err-order-already-completed)
        (asserts! (> current-time (get dispute-deadline escrow)) err-unauthorized)
        (asserts! (not (is-eq (get status order) order-disputed)) err-order-not-pending)
        
        ;; Release funds to seller
        (map-set user-balances seller (+ (get-user-balance seller) amount))
        (map-set user-balances contract-owner (+ (get-user-balance contract-owner) platform-fee))
        
        ;; Update order and escrow
        (map-set orders order-id (merge order {
            status: order-completed,
            completed-at: (some release-time),
            escrow-released: true,
            last-updated: release-time
        }))
        
        (map-set escrow-funds order-id (merge escrow {released: true}))
        
        (ok true)
    )
)

;; Admin functions

;; Set platform fee (owner only)
(define-public (set-platform-fee (new-fee uint))
    (begin
        (asserts! (is-contract-owner tx-sender) err-owner-only)
        (asserts! (<= new-fee u1000) err-invalid-fee) ;; Max 10%
        (var-set platform-fee-percentage new-fee)
        (ok true)
    )
)

;; Set dispute timeout (owner only)
(define-public (set-dispute-timeout (timeout-blocks uint))
    (begin
        (asserts! (is-contract-owner tx-sender) err-owner-only)
        (asserts! (>= timeout-blocks u100) err-invalid-amount) ;; Minimum 100 blocks
        (var-set dispute-timeout-blocks timeout-blocks)
        (ok true)
    )
)

;; Pause/unpause contract (owner only)
(define-public (set-contract-paused (paused bool))
    (begin
        (asserts! (is-contract-owner tx-sender) err-owner-only)
        (var-set contract-paused paused)
        (ok true)
    )
)

;; Add/remove moderator (owner only)
(define-public (set-moderator (moderator principal) (authorized bool))
    (begin
        (asserts! (is-contract-owner tx-sender) err-owner-only)
        (map-set authorized-moderators moderator authorized)
        (ok true)
    )
)