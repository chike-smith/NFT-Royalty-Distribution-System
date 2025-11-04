;; NFT Royalty Distribution System
;; A robust contract for managing NFT sales and automatic royalty distribution

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-invalid-percentage (err u103))
(define-constant err-already-exists (err u104))
(define-constant err-insufficient-funds (err u105))
(define-constant err-invalid-recipient (err u106))
(define-constant err-transfer-failed (err u107))

;; Data Variables
(define-data-var platform-fee-percentage uint u250) ;; 2.5% (basis points)

;; Data Maps
(define-map nft-metadata
    { token-id: uint }
    {
        creator: principal,
        royalty-percentage: uint,
        total-sales: uint,
        total-royalties: uint
    }
)

(define-map nft-owners
    { token-id: uint }
    { owner: principal }
)

(define-map royalty-recipients
    { token-id: uint, recipient: principal }
    { share-percentage: uint }
)

(define-map user-royalty-balance
    { user: principal }
    { balance: uint }
)

(define-map sale-history
    { token-id: uint, sale-id: uint }
    {
        seller: principal,
        buyer: principal,
        price: uint,
        royalty-paid: uint,
        timestamp: uint
    }
)

(define-data-var next-sale-id uint u0)

;; Read-only functions
(define-read-only (get-nft-metadata (token-id uint))
    (map-get? nft-metadata { token-id: token-id })
)

(define-read-only (get-nft-owner (token-id uint))
    (map-get? nft-owners { token-id: token-id })
)

(define-read-only (get-royalty-recipient (token-id uint) (recipient principal))
    (map-get? royalty-recipients { token-id: token-id, recipient: recipient })
)

(define-read-only (get-user-balance (user principal))
    (default-to { balance: u0 } (map-get? user-royalty-balance { user: user }))
)

(define-read-only (get-platform-fee)
    (var-get platform-fee-percentage)
)

(define-read-only (calculate-royalty (price uint) (royalty-percentage uint))
    (/ (* price royalty-percentage) u10000)
)

(define-read-only (get-sale-history (token-id uint) (sale-id uint))
    (map-get? sale-history { token-id: token-id, sale-id: sale-id })
)

;; Private functions
(define-private (add-to-balance (user principal) (amount uint))
    (let ((current-balance (get balance (get-user-balance user))))
        (begin
            (map-set user-royalty-balance
                { user: user }
                { balance: (+ current-balance amount) }
            )
            true
        )
    )
)

;; Public functions
(define-public (mint-nft (token-id uint) (royalty-percentage uint))
    (begin
        (asserts! (<= royalty-percentage u1000) err-invalid-percentage) ;; Max 10%
        (asserts! (is-none (map-get? nft-metadata { token-id: token-id })) err-already-exists)
        
        (map-set nft-metadata
            { token-id: token-id }
            {
                creator: tx-sender,
                royalty-percentage: royalty-percentage,
                total-sales: u0,
                total-royalties: u0
            }
        )
        (map-set nft-owners
            { token-id: token-id }
            { owner: tx-sender }
        )
        (ok true)
    )
)

(define-public (transfer-nft (token-id uint) (recipient principal))
    (let ((owner-data (unwrap! (get-nft-owner token-id) err-not-found)))
        (asserts! (is-eq tx-sender (get owner owner-data)) err-unauthorized)
        (asserts! (not (is-eq recipient tx-sender)) err-invalid-recipient)
        
        (map-set nft-owners
            { token-id: token-id }
            { owner: recipient }
        )
        (ok true)
    )
)

(define-public (sell-nft (token-id uint) (buyer principal) (price uint))
    (let (
        (owner-data (unwrap! (get-nft-owner token-id) err-not-found))
        (metadata (unwrap! (get-nft-metadata token-id) err-not-found))
        (royalty-amount (calculate-royalty price (get royalty-percentage metadata)))
        (platform-fee (calculate-royalty price (var-get platform-fee-percentage)))
        (seller-amount (- (- price royalty-amount) platform-fee))
        (sale-id (var-get next-sale-id))
    )
        (asserts! (is-eq tx-sender (get owner owner-data)) err-unauthorized)
        (asserts! (>= price (+ royalty-amount platform-fee)) err-insufficient-funds)
        
        (try! (stx-transfer? price buyer tx-sender))
        (try! (stx-transfer? seller-amount tx-sender tx-sender))
        (try! (stx-transfer? platform-fee tx-sender contract-owner))
        
        (add-to-balance (get creator metadata) royalty-amount)
        
        (map-set nft-owners { token-id: token-id } { owner: buyer })
        (map-set nft-metadata
            { token-id: token-id }
            (merge metadata {
                total-sales: (+ (get total-sales metadata) u1),
                total-royalties: (+ (get total-royalties metadata) royalty-amount)
            })
        )
        
        (map-set sale-history
            { token-id: token-id, sale-id: sale-id }
            {
                seller: tx-sender,
                buyer: buyer,
                price: price,
                royalty-paid: royalty-amount,
                timestamp: block-height
            }
        )
        
        (var-set next-sale-id (+ sale-id u1))
        (ok true)
    )
)

(define-public (withdraw-royalties)
    (let (
        (balance-data (get-user-balance tx-sender))
        (amount (get balance balance-data))
    )
        (asserts! (> amount u0) err-insufficient-funds)
        
        (map-set user-royalty-balance
            { user: tx-sender }
            { balance: u0 }
        )
        
        (match (stx-transfer? amount contract-owner tx-sender)
            success (ok amount)
            error err-transfer-failed
        )
    )
)

(define-public (add-royalty-recipient (token-id uint) (recipient principal) (share uint))
    (let ((metadata (unwrap! (get-nft-metadata token-id) err-not-found)))
        (asserts! (is-eq tx-sender (get creator metadata)) err-unauthorized)
        (asserts! (<= share u10000) err-invalid-percentage)
        
        (map-set royalty-recipients
            { token-id: token-id, recipient: recipient }
            { share-percentage: share }
        )
        (ok true)
    )
)

(define-public (update-platform-fee (new-fee uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (<= new-fee u1000) err-invalid-percentage)
        (var-set platform-fee-percentage new-fee)
        (ok true)
    )
)

(define-public (update-royalty-percentage (token-id uint) (new-percentage uint))
    (let ((metadata (unwrap! (get-nft-metadata token-id) err-not-found)))
        (asserts! (is-eq tx-sender (get creator metadata)) err-unauthorized)
        (asserts! (<= new-percentage u1000) err-invalid-percentage)
        
        (map-set nft-metadata
            { token-id: token-id }
            (merge metadata { royalty-percentage: new-percentage })
        )
        (ok true)
    )
)

(define-public (burn-nft (token-id uint))
    (let ((owner-data (unwrap! (get-nft-owner token-id) err-not-found)))
        (asserts! (is-eq tx-sender (get owner owner-data)) err-unauthorized)
        (map-delete nft-owners { token-id: token-id })
        (map-delete nft-metadata { token-id: token-id })
        (ok true)
    )
)