# File: R/trading_key.R
# The local check that the signing key is a separate trading (agent) key and not
# the account's own key.

#' Assert That the Signing Key Is a Separate Trading Key
#'
#' Refuses a signing key whose own address is the account's address. A
#' Hyperliquid account is controlled by its main key; a trading (agent) wallet is
#' a different key the account has approved to place orders on its behalf. A
#' program that trades must be given only the second kind, so that a leaked
#' trading key is not the key to the account itself. This function derives the
#' signer's address from the private key and compares it with the configured
#' account address. It is computed **locally**: no request is made, and nothing
#' is read from the venue.
#'
#' It fails closed. Anything that stops the comparison from proving the key is a
#' separate trading key is a refusal, not a pass: no key, no configured account
#' address (the account is then the key's own address, because that is what the
#' clients fall back to), or equal addresses. Each refusal is a
#' `hyperliquid_trading_key_error` carrying a `reason` field (`"no_key"`,
#' `"account_address_missing"` or `"signer_is_account"`).
#'
#' What the check cannot show: that the venue has actually approved the key as an
#' agent, or what the venue lets an agent sign. It shows only that the key is not
#' the address of the account it is told to act for.
#'
#' A client built with `trading_only = TRUE` (see [HyperliquidBase]) runs this
#' check itself whenever it is given a key. The trading program also calls it
#' directly at start.
#'
#' @param keys (list) wallet credentials from [get_api_keys()]. Only
#'   `private_key` and `account_address` are read; the `wallet_address` field is
#'   ignored and the signer's address is derived afresh from the key. Defaults to
#'   `get_api_keys()`.
#' @return (data.table) a single-row table, returned invisibly, describing the key
#'   that passed:
#'   - signer_address (character) the lowercase `0x` address derived from the key.
#'   - account_address (character) the lowercase `0x` account address it acts for.
#'
#' @examples
#' \dontrun{
#' # At program start, before any order is placed; aborts unless the key is a
#' # separate trading key:
#' hyperliquid_assert_trading_key(get_api_keys())
#' }
#'
#' @importFrom data.table data.table
#' @export
hyperliquid_assert_trading_key <- function(keys = get_api_keys()) {
  assert_args_hyperliquid_assert_trading_key(keys)
  if (is.null(keys$private_key)) {
    abort_hyperliquid_trading_key_error(
      paste0(
        "Cannot confirm the signing key is a separate trading key: no private key is set. ",
        "Refusing."
      ),
      reason = "no_key"
    )
  }
  signer_address <- tolower(ethsign::eth_address(keys$private_key))
  if (is.null(keys$account_address) || !nzchar(keys$account_address)) {
    abort_hyperliquid_trading_key_error(
      paste0(
        "Cannot confirm the signing key is a separate trading key: no account address is ",
        "configured, so the account would be the key's own address (",
        signer_address,
        "). Set HYPERLIQUID_ACCOUNT_ADDRESS to the main account's address and sign with ",
        "an approved trading (agent) key. Refusing."
      ),
      reason = "account_address_missing",
      signer_address = signer_address
    )
  }
  account_address <- validate_address(keys$account_address)
  if (identical(signer_address, account_address)) {
    abort_hyperliquid_trading_key_error(
      paste0(
        "The signing key's address (",
        signer_address,
        ") is the account's own address: this is the account's main key, not a trading ",
        "(agent) key. Approve a separate trading wallet on the venue and sign with that. ",
        "Refusing."
      ),
      reason = "signer_is_account",
      signer_address = signer_address,
      account_address = account_address
    )
  }
  return(invisible(assert_return_hyperliquid_assert_trading_key(
    data.table::data.table(
      signer_address = signer_address,
      account_address = account_address
    )
  )))
}
