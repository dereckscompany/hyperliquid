# File: tests/testthat/fixtures-readiness.R
# Fixture data for the four readiness reads (userAbstraction, extraAgents,
# activeAssetData, exchangeStatus). Each function returns the R list (or string)
# that jsonlite::fromJSON(simplifyVector = FALSE) yields for one /info reply.
# Every fixture is AUTHORED SYNTHETIC DATA, shaped like the venue's documented
# replies (same keys, nesting and value types) and never captured from a live
# account, not even scrubbed. Addresses follow the patterned scheme
# (`0x000...000N`); the timestamps and prices are invented round numbers. This is
# a public repository: nothing here may ever be replaced with a live capture.

fixture_user_abstraction <- function() {
  return("unifiedAccount")
}

fixture_extra_agents <- function() {
  return(list(
    list(
      name = "trading-wallet-a",
      address = "0x00000000000000000000000000000000000000a1",
      validUntil = 1782000000000
    ),
    list(
      name = "trading-wallet-b",
      address = "0x00000000000000000000000000000000000000B2",
      validUntil = 1783000000000
    )
  ))
}

fixture_active_asset_data <- function(coin = "BTC", type = "cross", value = 5, raw_usd = NULL) {
  leverage <- list(type = type, value = value)
  if (!is.null(raw_usd)) {
    leverage$rawUsd <- raw_usd
  }
  return(list(
    user = "0x0000000000000000000000000000000000000001",
    coin = coin,
    leverage = leverage,
    maxTradeSzs = list("1000.0", "1000.0"),
    availableToTrade = list("2000.0", "2000.0"),
    markPx = "60000.0"
  ))
}

fixture_exchange_status_time <- function() {
  return(list(specialStatuses = NULL, time = 1780809634220))
}
