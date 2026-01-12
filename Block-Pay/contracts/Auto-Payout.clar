;; Time-Based Payment Streaming Protocol Smart Contract
;; Enables continuous, block-based payment flows on the Stacks blockchain
;; Supports salary payments, token vesting, subscriptions, and progressive fund releases
;; Works with STX and SIP-010 fungible tokens using precise time-weighted calculations

(use-trait sip-010-token .sip-010-trait.sip-010-trait)

;; Error codes for failed operations
(define-constant ERR-UNAUTHORIZED-ACCESS (err u100))
(define-constant ERR-STREAM-NOT-FOUND (err u101))
(define-constant ERR-ALREADY-TERMINATED (err u102))
(define-constant ERR-INSUFFICIENT-FUNDS (err u103))
(define-constant ERR-INVALID-TIME-PARAMS (err u104))
(define-constant ERR-INVALID-AMOUNT (err u105))
(define-constant ERR-STREAM-COMPLETED (err u106))
(define-constant ERR-NO-WITHDRAWABLE-FUNDS (err u107))
(define-constant ERR-SAME-SENDER-RECIPIENT (err u108))
(define-constant ERR-ZERO-AMOUNT (err u109))
(define-constant ERR-INVALID-STREAM-ID (err u110))

;; Stream data structure holding all payment stream information
(define-map payment-streams
  { stream-id: uint }
  {
    sender: principal,
    recipient: principal,
    token-address: (optional principal),
    start-block: uint,
    end-block: uint,
    total-amount: uint,
    withdrawn-amount: uint,
    terminated: bool
  }
)

;; Counter for generating unique stream identifiers
(define-data-var stream-id-counter uint u1)

;; Returns the minimum of two values
(define-private (min (value-a uint) (value-b uint))
  (if (<= value-a value-b) 
    value-a 
    value-b)
)

;; Checks if stream ID exists in the system
(define-private (stream-exists (stream-id uint))
  (and 
    (> stream-id u0) 
    (< stream-id (var-get stream-id-counter)))
)

;; Calculates withdrawable amount based on elapsed time
;; Returns earned amount minus already withdrawn for active streams
;; Returns full remaining balance for completed streams
(define-private (compute-withdrawable-amount (stream-id uint))
  (let (
    (stream-data (unwrap! (map-get? payment-streams { stream-id: stream-id }) ERR-STREAM-NOT-FOUND))
    (current-block block-height)
    (start-block (get start-block stream-data))
    (end-block (get end-block stream-data))
    (total-amount (get total-amount stream-data))
    (withdrawn-amount (get withdrawn-amount stream-data))
    (is-terminated (get terminated stream-data))
  )
    (if is-terminated
      ERR-ALREADY-TERMINATED
      (if (> current-block end-block)
        ;; Stream completed, return full remaining balance
        (ok (- total-amount withdrawn-amount))
        ;; Stream active, calculate proportional amount
        (let (
          (total-duration (- end-block start-block))
          (elapsed-blocks (- (min current-block end-block) start-block))
          (earned-amount (/ (* total-amount elapsed-blocks) total-duration))
        )
          (ok (- earned-amount withdrawn-amount))
        )
      )
    )
  )
)

;; Safely transfers STX only if amount is greater than zero
(define-private (safe-stx-transfer (amount uint) (recipient principal))
  (if (> amount u0)
    (as-contract (stx-transfer? amount (as-contract tx-sender) recipient))
    (ok true)
  )
)

;; Creates a new STX payment stream with time-based release
;; Locks STX in contract escrow until earned by recipient over time
;; Returns new stream ID on success
(define-public (create-stx-stream 
  (recipient principal) 
  (start-block uint) 
  (end-block uint) 
  (amount uint))
  (begin
    ;; Validate sender and recipient are different
    (asserts! (not (is-eq tx-sender recipient)) ERR-SAME-SENDER-RECIPIENT)
    
    ;; Validate time parameters
    (asserts! (> end-block start-block) ERR-INVALID-TIME-PARAMS)
    (asserts! (>= start-block block-height) ERR-INVALID-TIME-PARAMS)
    
    ;; Validate amount
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    
    ;; Transfer STX to contract escrow
    (asserts! (is-ok (stx-transfer? amount tx-sender (as-contract tx-sender))) 
              ERR-INSUFFICIENT-FUNDS)
    
    ;; Create stream record and generate ID
    (let ((new-stream-id (var-get stream-id-counter)))
      (map-set payment-streams 
        { stream-id: new-stream-id }
        {
          sender: tx-sender,
          recipient: recipient,
          token-address: none,
          start-block: start-block,
          end-block: end-block,
          total-amount: amount,
          withdrawn-amount: u0,
          terminated: false
        }
      )
      
      ;; Increment counter for next stream
      (var-set stream-id-counter (+ new-stream-id u1))
      
      (ok new-stream-id)
    )
  )
)

;; Creates a new SIP-010 token payment stream with time-based release
;; Locks tokens in contract escrow until earned by recipient over time
;; Returns new stream ID on success
(define-public (create-token-stream 
  (recipient principal) 
  (token <sip-010-token>) 
  (start-block uint) 
  (end-block uint) 
  (amount uint))
  (begin
    ;; Validate sender and recipient are different
    (asserts! (not (is-eq tx-sender recipient)) ERR-SAME-SENDER-RECIPIENT)
    
    ;; Validate time parameters
    (asserts! (> end-block start-block) ERR-INVALID-TIME-PARAMS)
    (asserts! (>= start-block block-height) ERR-INVALID-TIME-PARAMS)
    
    ;; Validate amount
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    
    ;; Transfer tokens to contract escrow
    (asserts! (is-ok (contract-call? token transfer 
                                    amount 
                                    tx-sender 
                                    (as-contract tx-sender) 
                                    none)) 
              ERR-INSUFFICIENT-FUNDS)
    
    ;; Create stream record with token reference
    (let ((new-stream-id (var-get stream-id-counter))
          (token-principal (contract-of token)))
      (map-set payment-streams 
        { stream-id: new-stream-id }
        {
          sender: tx-sender,
          recipient: recipient,
          token-address: (some token-principal),
          start-block: start-block,
          end-block: end-block,
          total-amount: amount,
          withdrawn-amount: u0,
          terminated: false
        }
      )
      
      ;; Increment counter for next stream
      (var-set stream-id-counter (+ new-stream-id u1))
      
      (ok new-stream-id)
    )
  )
)

;; Withdraws earned STX from an active stream
;; Calculates amount based on time elapsed and transfers to recipient
;; Updates withdrawal total in stream record
(define-public (withdraw-from-stx-stream (stream-id uint))
  (begin
    ;; Validate stream ID exists
    (asserts! (stream-exists stream-id) ERR-INVALID-STREAM-ID)
    
    (let (
      (stream-data (unwrap! (map-get? payment-streams { stream-id: stream-id }) ERR-STREAM-NOT-FOUND))
    )
      ;; Only recipient can withdraw
      (asserts! (is-eq tx-sender (get recipient stream-data)) ERR-UNAUTHORIZED-ACCESS)
      
      ;; Stream must not be terminated
      (asserts! (not (get terminated stream-data)) ERR-ALREADY-TERMINATED)
      
      ;; Must be STX stream
      (asserts! (is-none (get token-address stream-data)) ERR-UNAUTHORIZED-ACCESS)
      
      ;; Calculate and transfer withdrawable amount
      (let ((withdrawable (compute-withdrawable-amount stream-id)))
        (if (is-ok withdrawable)
          (let ((amount-to-withdraw (unwrap-panic withdrawable)))
            ;; Must have funds available
            (asserts! (> amount-to-withdraw u0) ERR-NO-WITHDRAWABLE-FUNDS)
            
            ;; Transfer STX to recipient
            (asserts! (is-ok (safe-stx-transfer amount-to-withdraw (get recipient stream-data))) 
                     ERR-INSUFFICIENT-FUNDS)
            
            ;; Update withdrawal record
            (map-set payment-streams
              { stream-id: stream-id }
              (merge stream-data { withdrawn-amount: (+ (get withdrawn-amount stream-data) amount-to-withdraw) })
            )
            
            (ok amount-to-withdraw)
          )
          withdrawable
        )
      )
    )
  )
)

;; Withdraws earned tokens from an active stream
;; Calculates amount based on time elapsed and transfers to recipient
;; Updates withdrawal total in stream record
(define-public (withdraw-from-token-stream (stream-id uint) (token <sip-010-token>))
  (begin
    ;; Validate stream ID exists
    (asserts! (stream-exists stream-id) ERR-INVALID-STREAM-ID)
    
    (let (
      (stream-data (unwrap! (map-get? payment-streams { stream-id: stream-id }) ERR-STREAM-NOT-FOUND))
      (provided-token (contract-of token))
    )
      ;; Only recipient can withdraw
      (asserts! (is-eq tx-sender (get recipient stream-data)) ERR-UNAUTHORIZED-ACCESS)
      
      ;; Stream must not be terminated
      (asserts! (not (get terminated stream-data)) ERR-ALREADY-TERMINATED)
      
      ;; Must be token stream
      (asserts! (is-some (get token-address stream-data)) ERR-UNAUTHORIZED-ACCESS)
      
      ;; Token must match stream token
      (asserts! (is-eq (some provided-token) (get token-address stream-data)) ERR-UNAUTHORIZED-ACCESS)
      
      ;; Calculate and transfer withdrawable amount
      (let ((withdrawable (compute-withdrawable-amount stream-id)))
        (if (is-ok withdrawable)
          (let ((amount-to-withdraw (unwrap-panic withdrawable)))
            ;; Must have funds available
            (asserts! (> amount-to-withdraw u0) ERR-NO-WITHDRAWABLE-FUNDS)
            
            ;; Transfer tokens to recipient
            (asserts! (is-ok (as-contract (contract-call? token transfer 
                                                        amount-to-withdraw 
                                                        (as-contract tx-sender) 
                                                        (get recipient stream-data)
                                                        none))) 
                     ERR-INSUFFICIENT-FUNDS)
            
            ;; Update withdrawal record
            (map-set payment-streams
              { stream-id: stream-id }
              (merge stream-data { withdrawn-amount: (+ (get withdrawn-amount stream-data) amount-to-withdraw) })
            )
            
            (ok amount-to-withdraw)
          )
          withdrawable
        )
      )
    )
  )
)

;; Cancels an active STX stream and distributes funds
;; Sends earned portion to recipient and refunds unearned to sender
;; Marks stream as terminated
(define-public (cancel-stx-stream (stream-id uint))
  (begin
    ;; Validate stream ID exists
    (asserts! (stream-exists stream-id) ERR-INVALID-STREAM-ID)
    
    (let (
      (stream-data (unwrap! (map-get? payment-streams { stream-id: stream-id }) ERR-STREAM-NOT-FOUND))
      (current-block block-height)
    )
      ;; Only sender can cancel
      (asserts! (is-eq tx-sender (get sender stream-data)) ERR-UNAUTHORIZED-ACCESS)
      
      ;; Stream must not already be terminated
      (asserts! (not (get terminated stream-data)) ERR-ALREADY-TERMINATED)
      
      ;; Must be STX stream
      (asserts! (is-none (get token-address stream-data)) ERR-UNAUTHORIZED-ACCESS)
      
      ;; Calculate distribution amounts
      (let (
        (start-block (get start-block stream-data))
        (end-block (get end-block stream-data))
        (total-amount (get total-amount stream-data))
        (already-withdrawn (get withdrawn-amount stream-data))
        (recipient-address (get recipient stream-data))
        (sender-address (get sender stream-data))
        (total-duration (- end-block start-block))
        (elapsed-duration (- (min current-block end-block) start-block))
        (total-earned (/ (* total-amount elapsed-duration) total-duration))
        (recipient-balance (- total-earned already-withdrawn))
        (sender-refund (- total-amount total-earned))
      )
        ;; Transfer remaining earned to recipient
        (if (> recipient-balance u0)
          (asserts! (is-ok (safe-stx-transfer recipient-balance recipient-address)) 
                   ERR-INSUFFICIENT-FUNDS)
          true
        )
        
        ;; Refund unearned to sender
        (if (> sender-refund u0)
          (asserts! (is-ok (safe-stx-transfer sender-refund sender-address)) 
                   ERR-INSUFFICIENT-FUNDS)
          true
        )
        
        ;; Mark stream as terminated
        (map-set payment-streams
          { stream-id: stream-id }
          (merge stream-data { 
            terminated: true,
            withdrawn-amount: (+ already-withdrawn recipient-balance)
          })
        )
        
        (ok true)
      )
    )
  )
)

;; Cancels an active token stream and distributes funds
;; Sends earned portion to recipient and refunds unearned to sender
;; Marks stream as terminated
(define-public (cancel-token-stream (stream-id uint) (token <sip-010-token>))
  (begin
    ;; Validate stream ID exists
    (asserts! (stream-exists stream-id) ERR-INVALID-STREAM-ID)
    
    (let (
      (stream-data (unwrap! (map-get? payment-streams { stream-id: stream-id }) ERR-STREAM-NOT-FOUND))
      (current-block block-height)
      (provided-token (contract-of token))
    )
      ;; Only sender can cancel
      (asserts! (is-eq tx-sender (get sender stream-data)) ERR-UNAUTHORIZED-ACCESS)
      
      ;; Stream must not already be terminated
      (asserts! (not (get terminated stream-data)) ERR-ALREADY-TERMINATED)
      
      ;; Must be token stream
      (asserts! (is-some (get token-address stream-data)) ERR-UNAUTHORIZED-ACCESS)
      
      ;; Token must match stream token
      (asserts! (is-eq (some provided-token) (get token-address stream-data)) ERR-UNAUTHORIZED-ACCESS)
      
      ;; Calculate distribution amounts
      (let (
        (start-block (get start-block stream-data))
        (end-block (get end-block stream-data))
        (total-amount (get total-amount stream-data))
        (already-withdrawn (get withdrawn-amount stream-data))
        (recipient-address (get recipient stream-data))
        (sender-address (get sender stream-data))
        (total-duration (- end-block start-block))
        (elapsed-duration (- (min current-block end-block) start-block))
        (total-earned (/ (* total-amount elapsed-duration) total-duration))
        (recipient-balance (- total-earned already-withdrawn))
        (sender-refund (- total-amount total-earned))
      )
        ;; Transfer remaining earned to recipient
        (if (> recipient-balance u0)
          (asserts! (is-ok (as-contract (contract-call? token transfer 
                                                      recipient-balance 
                                                      (as-contract tx-sender) 
                                                      recipient-address
                                                      none))) 
                   ERR-INSUFFICIENT-FUNDS)
          true
        )
        
        ;; Refund unearned to sender
        (if (> sender-refund u0)
          (asserts! (is-ok (as-contract (contract-call? token transfer 
                                                       sender-refund 
                                                       (as-contract tx-sender) 
                                                       sender-address
                                                       none))) 
                   ERR-INSUFFICIENT-FUNDS)
          true
        )
        
        ;; Mark stream as terminated
        (map-set payment-streams
          { stream-id: stream-id }
          (merge stream-data { 
            terminated: true,
            withdrawn-amount: (+ already-withdrawn recipient-balance)
          })
        )
        
        (ok true)
      )
    )
  )
)

;; Returns complete stream data for given stream ID
(define-read-only (get-stream-details (stream-id uint))
  (begin
    ;; Validate stream ID exists
    (asserts! (stream-exists stream-id) ERR-INVALID-STREAM-ID)
    
    (match (map-get? payment-streams { stream-id: stream-id })
      stream-info (ok stream-info)
      ERR-STREAM-NOT-FOUND)
  )
)

;; Returns current withdrawable balance for given stream ID
(define-read-only (get-withdrawable-amount (stream-id uint))
  (begin
    ;; Validate stream ID exists
    (asserts! (stream-exists stream-id) ERR-INVALID-STREAM-ID)
    
    (compute-withdrawable-amount stream-id)
  )
)

;; Returns current status of stream: "terminated", "completed", "completed-with-balance", or "active"
(define-read-only (get-stream-status (stream-id uint))
  (begin
    ;; Validate stream ID exists
    (asserts! (stream-exists stream-id) ERR-INVALID-STREAM-ID)
    
    (let (
      (stream-data (unwrap! (map-get? payment-streams { stream-id: stream-id }) ERR-STREAM-NOT-FOUND))
      (current-block block-height)
    )
      (if (get terminated stream-data)
        (ok "terminated")
        (if (>= current-block (get end-block stream-data))
          (if (is-eq (get withdrawn-amount stream-data) (get total-amount stream-data))
            (ok "completed")
            (ok "completed-with-balance")
          )
          (ok "active")
        )
      )
    )
  )
)