# File: R/constants.R
# Package-wide constants: candle intervals (+ their durations in seconds), the
# order-side wire map, time-in-force values, and order-grouping values. These
# are the small fixed vocabularies the validators and parsers check against.

#' Hyperliquid Candle Intervals
#'
#' The 14 candle intervals accepted by Hyperliquid's `candleSnapshot` endpoint,
#' in ascending order. Unlike some other venues there is no `1s` or `6h`
#' interval.
#'
#' @format A character vector of 14 interval codes.
#'
#' @examples
#' HYPERLIQUID_INTERVALS
#'
#' @export
HYPERLIQUID_INTERVALS <- c(
  "1m",
  "3m",
  "5m",
  "15m",
  "30m",
  "1h",
  "2h",
  "4h",
  "8h",
  "12h",
  "1d",
  "3d",
  "1w",
  "1M"
)

#' Candle Interval Durations in Seconds
#'
#' Maps each [HYPERLIQUID_INTERVALS] code to its duration in seconds, used to
#' segment and backfill kline requests (Hyperliquid returns at most ~5000
#' candles per `candleSnapshot` call). `"1M"` is approximated as 30 days, the
#' conventional value for window arithmetic; calendar-month boundaries are not
#' resolved here.
#'
#' @format A named numeric vector keyed by interval code.
#'
#' @keywords internal
#' @noRd
hyperliquid_interval_to_seconds <- c(
  "1m" = 60,
  "3m" = 180,
  "5m" = 300,
  "15m" = 900,
  "30m" = 1800,
  "1h" = 3600,
  "2h" = 7200,
  "4h" = 14400,
  "8h" = 28800,
  "12h" = 43200,
  "1d" = 86400,
  "3d" = 259200,
  "1w" = 604800,
  "1M" = 2592000
)

#' Order-Side Wire Map (friendly -> Hyperliquid wire)
#'
#' Hyperliquid encodes the order side as `"B"` (bid / buy) and `"A"` (ask /
#' sell). This maps the friendly lowercase side to its wire code; invert with
#' `ORDER_SIDE_FROM_WIRE` when parsing responses.
#'
#' @format A named character vector `c(buy = "B", sell = "A")`.
#'
#' @keywords internal
#' @noRd
ORDER_SIDE <- c(buy = "B", sell = "A")

#' Order-Side Wire Map (Hyperliquid wire -> friendly)
#'
#' The inverse of `ORDER_SIDE`: maps Hyperliquid's `"B"`/`"A"` wire codes back
#' to the friendly `"buy"`/`"sell"` labels used in returned tables.
#'
#' @format A named character vector `c(B = "buy", A = "sell")`.
#'
#' @keywords internal
#' @noRd
ORDER_SIDE_FROM_WIRE <- c(B = "buy", A = "sell")

#' Time-in-Force Values
#'
#' The time-in-force codes accepted in a limit order's wire type: `"Alo"`
#' (add-liquidity-only / post-only), `"Ioc"` (immediate-or-cancel), and `"Gtc"`
#' (good-til-cancelled).
#'
#' @format A character vector of 3 time-in-force codes.
#'
#' @keywords internal
#' @noRd
TIF_VALUES <- c("Alo", "Ioc", "Gtc")

#' Order Grouping Values
#'
#' The grouping codes accepted by the `order` action: `"na"` (independent
#' orders), `"normalTpsl"`, and `"positionTpsl"` (the two take-profit/stop-loss
#' bracketing modes).
#'
#' @format A character vector of 3 grouping codes.
#'
#' @keywords internal
#' @noRd
GROUPING_VALUES <- c("na", "normalTpsl", "positionTpsl")

#' Client-Order-Id (cloid) Format Pattern
#'
#' The single source of truth for Hyperliquid's `cloid` format: a `0x` prefix
#' followed by exactly 32 hex characters (16 bytes / 128 bits), matched
#' case-insensitively. Shared by `is_cloid()`, `as_cloid()`, and the internal
#' order-boundary `validate_cloid()`.
#'
#' @format A scalar character regular expression.
#'
#' @keywords internal
#' @noRd
CLOID_PATTERN <- "^0[xX][0-9a-fA-F]{32}$"

#' Hyperliquid Methods That Move Funds
#'
#' The public methods of [HyperliquidTransfers] that move money out of, or
#' within, an account: the spot-to-perp class switch, the dollar, spot and asset
#' sends, the bridge withdrawal, the sub-account transfers (dollar and spot) and
#' the vault transfer. A client built with `trading_only = TRUE` (see
#' [HyperliquidBase]) refuses every one of them with a
#' `hyperliquid_funds_movement_refused` error, so the object a trading program
#' is given cannot reach them. A program that wraps the clients can compare its
#' own public methods with this list to prove none of them is exposed.
#'
#' @format A character vector of 8 method names.
#'
#' @examples
#' HYPERLIQUID_FUNDS_MOVING_METHODS
#'
#' @export
HYPERLIQUID_FUNDS_MOVING_METHODS <- c(
  "usd_class_transfer",
  "usd_send",
  "spot_send",
  "withdraw",
  "send_asset",
  "sub_account_transfer",
  "sub_account_spot_transfer",
  "vault_transfer"
)

#' L1 Action Types a Trading-Only Client May Sign
#'
#' The exchange-domain (L1) action types a client built with
#' `trading_only = TRUE` is allowed to sign: placing, modifying and cancelling
#' orders, scheduling a cancel, and the leverage and isolated-margin settings.
#' It is an allow-list on purpose: an L1 action type that is not named here, for
#' example a transfer type added to the package later, is refused, so the guard
#' fails closed. Every user-signed action is refused outright (the venue's
#' account-key scheme), whatever its type.
#'
#' @format A character vector of 7 wire action types.
#'
#' @keywords internal
#' @noRd
HYPERLIQUID_TRADING_ACTION_TYPES <- c(
  "order",
  "batchModify",
  "cancel",
  "cancelByCloid",
  "scheduleCancel",
  "updateLeverage",
  "updateIsolatedMargin"
)

#' User-Abstraction (Account Mode) Values the Venue Documents
#'
#' The five strings the venue documents as the reply of its `userAbstraction`
#' request (page `for-developers/api/info-endpoint`, section "Query a user's
#' abstraction state"). The strict reader of that request accepts exactly these
#' and raises a `hyperliquid_response_shape_error` on any other string, so a
#' value added by the venue later is refused and never read as a known mode. The
#' venue's pages do not say which of `"default"` and `"disabled"` is the
#' "standard" mode of its account-modes page, so this package does not map the
#' strings to a mode name: the caller compares the string.
#'
#' @format A character vector of 5 documented reply values.
#'
#' @keywords internal
#' @noRd
HYPERLIQUID_USER_ABSTRACTIONS <- c(
  "default",
  "disabled",
  "unifiedAccount",
  "portfolioMargin",
  "dexAbstraction"
)

#' Margin Modes the Venue Documents for a Coin's Leverage
#'
#' The two `leverage.type` strings the venue shows in its `activeAssetData`
#' reply (page `for-developers/api/info-endpoint/perpetuals`, section "Retrieve
#' User's Active Asset Data"): `"cross"` and `"isolated"`. The strict reader of
#' that request accepts exactly these; any other string (for example a
#' strict-isolated label) raises a `hyperliquid_response_shape_error`.
#'
#' @format A character vector of 2 margin-mode strings.
#'
#' @keywords internal
#' @noRd
HYPERLIQUID_MARGIN_MODES <- c("cross", "isolated")
