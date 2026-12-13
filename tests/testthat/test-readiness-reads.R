# Offline tests for the four read-only readiness requests (account mode,
# approved trading wallets, per-coin leverage and margin mode, the venue's clock)
# and for the on-demand metadata refresh. The parsers are strict: a reply that is
# not the documented shape raises a `hyperliquid_response_shape_error`, never a
# default. Nothing here signs anything or sends a request: the transport is a
# mock and the tests that exercise the methods assert what was posted.

source(testthat::test_path("fixtures-readiness.R"))
box::use(./mock_router[.mock_routes])

ADDR <- "0x0000000000000000000000000000000000000001"

mk_json_response <- function(data) {
  return(httr2::response(
    status_code = 200L,
    headers = list(`Content-Type` = "application/json"),
    body = charToRaw(as.character(jsonlite::toJSON(data, auto_unbox = TRUE, null = "null")))
  ))
}

posted_body <- function(req) {
  data <- req$body$data
  if (is.raw(data)) {
    data <- rawToChar(data)
  }
  return(jsonlite::fromJSON(as.character(data), simplifyVector = FALSE))
}

# Serve `reply` for every request and record each posted body in the returned
# environment (`n` requests, `bodies` in order, `paths` of the URLs).
local_serving <- function(reply, frame = parent.frame()) {
  state <- new.env()
  state$n <- 0L
  state$bodies <- list()
  state$paths <- character(0)
  httr2::local_mocked_responses(
    function(req) {
      state$n <- state$n + 1L
      state$bodies[[state$n]] <- posted_body(req)
      state$paths[[state$n]] <- httr2::url_parse(req$url)$path
      return(mk_json_response(reply))
    },
    env = frame
  )
  return(state)
}

# A client with no signing key at all: the reads need only an address.
no_key <- function() {
  return(list(private_key = NULL, account_address = NULL, wallet_address = NULL))
}

expect_shape_error <- function(expr, request_type) {
  err <- tryCatch(expr, error = function(e) e)
  expect_s3_class(err, "hyperliquid_response_shape_error")
  expect_s3_class(err, "hyperliquid_error")
  expect_identical(err[["request_type"]], request_type)
  return(invisible(err))
}

# ---- parse_user_abstraction ---------------------------------------------------

test_that("parse_user_abstraction returns the venue's string verbatim for every documented value", {
  for (value in hyperliquid:::HYPERLIQUID_USER_ABSTRACTIONS) {
    dt <- hyperliquid:::parse_user_abstraction(value)
    expect_s3_class(dt, "data.table")
    expect_named(dt, "abstraction")
    expect_identical(dt$abstraction, value)
  }
  expect_setequal(
    hyperliquid:::HYPERLIQUID_USER_ABSTRACTIONS,
    c("default", "disabled", "unifiedAccount", "portfolioMargin", "dexAbstraction")
  )
})

test_that("parse_user_abstraction refuses every reply that is not a documented string", {
  bad <- list(
    NULL,
    list(),
    "",
    NA_character_,
    "standard",
    "UnifiedAccount",
    "unifiedAccount ",
    c("default", "disabled"),
    list("default"),
    list(abstraction = "default"),
    1,
    TRUE
  )
  for (reply in bad) {
    expect_shape_error(hyperliquid:::parse_user_abstraction(reply), "userAbstraction")
  }
})

# ---- parse_extra_agents -------------------------------------------------------

test_that("parse_extra_agents returns one typed row per approved wallet", {
  dt <- hyperliquid:::parse_extra_agents(fixture_extra_agents())
  expect_s3_class(dt, "data.table")
  expect_named(dt, c("agent_address", "name", "valid_until"))
  expect_identical(nrow(dt), 2L)
  # Addresses come back in lower case whatever the venue's casing.
  expect_identical(
    dt$agent_address,
    c("0x00000000000000000000000000000000000000a1", "0x00000000000000000000000000000000000000b2")
  )
  expect_identical(dt$name, c("trading-wallet-a", "trading-wallet-b"))
  expect_s3_class(dt$valid_until, "POSIXct")
  expect_identical(lubridate::tz(dt$valid_until), "UTC")
  expect_equal(
    as.numeric(dt$valid_until),
    c(1782000000, 1783000000)
  )
  expect_false(any(vapply(dt, is.list, logical(1L))))
})

test_that("parse_extra_agents gives a typed zero-row table for an empty array and keeps an empty name", {
  empty <- hyperliquid:::parse_extra_agents(list())
  expect_identical(nrow(empty), 0L)
  expect_identical(names(empty), c("agent_address", "name", "valid_until"))
  expect_s3_class(empty$valid_until, "POSIXct")

  unnamed <- fixture_extra_agents()[1L]
  unnamed[[1L]]$name <- ""
  dt <- hyperliquid:::parse_extra_agents(unnamed)
  expect_identical(dt$name, "")
})

test_that("parse_extra_agents refuses every reply that is not the documented array", {
  one <- function(...) {
    agent <- fixture_extra_agents()[[1L]]
    changes <- list(...)
    for (nm in names(changes)) {
      agent[nm] <- list(changes[[nm]])
    }
    return(list(agent))
  }
  without <- function(field) {
    agent <- fixture_extra_agents()[[1L]]
    agent[[field]] <- NULL
    return(list(agent))
  }
  bad <- list(
    null_reply = NULL,
    object_not_array = list(address = "0x00000000000000000000000000000000000000a1"),
    string_reply = "error",
    scalar_element = list("0x00000000000000000000000000000000000000a1"),
    no_address = without("address"),
    no_name = without("name"),
    no_valid_until = without("validUntil"),
    null_name = one(name = NULL),
    short_address = one(address = "0x1234"),
    non_hex_address = one(address = "0xZZ00000000000000000000000000000000000001"),
    numeric_name = one(name = 7),
    valid_until_string = one(validUntil = "1782000000000"),
    valid_until_zero = one(validUntil = 0),
    valid_until_negative = one(validUntil = -1),
    valid_until_nan = one(validUntil = NaN),
    second_element_bad = list(
      fixture_extra_agents()[[1L]],
      list(address = "0x00000000000000000000000000000000000000a1")
    )
  )
  for (nm in names(bad)) {
    expect_shape_error(hyperliquid:::parse_extra_agents(bad[[nm]]), "extraAgents")
  }
})

# ---- parse_active_asset_data --------------------------------------------------

test_that("parse_active_asset_data returns one typed row, cross and isolated", {
  cross <- hyperliquid:::parse_active_asset_data(fixture_active_asset_data(), "BTC", ADDR)
  expect_named(cross, c("coin", "leverage_type", "leverage_value", "leverage_raw_usd", "mark_px"))
  expect_identical(nrow(cross), 1L)
  expect_identical(cross$coin, "BTC")
  expect_identical(cross$leverage_type, "cross")
  expect_identical(cross$leverage_value, 5)
  expect_true(is.na(cross$leverage_raw_usd))
  expect_identical(cross$mark_px, 60000)
  expect_type(cross$leverage_value, "double")

  isolated <- hyperliquid:::parse_active_asset_data(
    fixture_active_asset_data(type = "isolated", value = 20, raw_usd = "12.5"),
    "BTC",
    ADDR
  )
  expect_identical(isolated$leverage_type, "isolated")
  expect_identical(isolated$leverage_value, 20)
  expect_identical(isolated$leverage_raw_usd, 12.5)
  expect_false(any(vapply(isolated, is.list, logical(1L))))
})

test_that("parse_active_asset_data matches the account address whatever its case", {
  dt <- hyperliquid:::parse_active_asset_data(fixture_active_asset_data(), "BTC", toupper(ADDR))
  expect_identical(nrow(dt), 1L)
})

test_that("parse_active_asset_data refuses every reply that is not the documented shape", {
  # modifyList() removes a field set to NULL, so `list(user = NULL)` is "no user".
  changed <- function(...) {
    return(utils::modifyList(fixture_active_asset_data(), list(...)))
  }
  # Replace the leverage object outright (modifyList() would merge into it).
  with_leverage <- function(leverage) {
    x <- fixture_active_asset_data()
    x["leverage"] <- list(leverage)
    return(x)
  }
  bad <- list(
    null_reply = NULL,
    empty_reply = list(),
    string_reply = "error",
    no_user = changed(user = NULL),
    other_user = changed(user = "0x0000000000000000000000000000000000000002"),
    no_coin = changed(coin = NULL),
    other_coin = fixture_active_asset_data(coin = "ETH"),
    no_leverage = changed(leverage = NULL),
    leverage_not_object = changed(leverage = 5),
    no_leverage_type = changed(leverage = list(type = NULL)),
    unknown_margin_mode = fixture_active_asset_data(type = "strictIsolated"),
    no_leverage_value = changed(leverage = list(value = NULL)),
    leverage_string = fixture_active_asset_data(value = "5"),
    leverage_fraction = fixture_active_asset_data(value = 2.5),
    leverage_zero = fixture_active_asset_data(value = 0),
    leverage_negative = fixture_active_asset_data(value = -3),
    raw_usd_number = fixture_active_asset_data(type = "isolated", raw_usd = 12.5),
    raw_usd_null = with_leverage(list(type = "isolated", value = 5, rawUsd = NULL)),
    no_mark = changed(markPx = NULL),
    mark_number = changed(markPx = 60000),
    mark_blank = changed(markPx = ""),
    mark_zero = changed(markPx = "0.0")
  )
  for (nm in names(bad)) {
    expect_shape_error(hyperliquid:::parse_active_asset_data(bad[[nm]], "BTC", ADDR), "activeAssetData")
  }
})

# ---- parse_server_time --------------------------------------------------------

test_that("parse_server_time returns the venue's time as one UTC POSIXct", {
  dt <- hyperliquid:::parse_server_time(fixture_exchange_status_time())
  expect_named(dt, "time")
  expect_identical(nrow(dt), 1L)
  expect_s3_class(dt$time, "POSIXct")
  expect_identical(lubridate::tz(dt$time), "UTC")
  expect_equal(as.numeric(dt$time), 1780809634.22)
})

test_that("parse_server_time refuses a reply without a usable time, where the lenient reader gives NA", {
  bad <- list(
    null_reply = NULL,
    empty_reply = list(),
    no_time = list(specialStatuses = NULL),
    time_string = list(time = "1780809634220"),
    time_zero = list(time = 0),
    time_negative = list(time = -5),
    time_null = list(time = NULL, specialStatuses = NULL),
    string_reply = "ok"
  )
  for (nm in names(bad)) {
    expect_shape_error(hyperliquid:::parse_server_time(bad[[nm]]), "exchangeStatus")
  }
  # The existing lenient parser of the same request is unchanged: an absent time
  # is NA, not an error.
  lenient <- hyperliquid:::parse_exchange_status(list(specialStatuses = NULL))
  expect_identical(nrow(lenient), 1L)
  expect_true(is.na(lenient$time))
})

# ---- the empty-shape constructors ---------------------------------------------

test_that("each empty constructor carries the same columns and types as a populated row", {
  populated <- list(
    user_abstraction = hyperliquid:::parse_user_abstraction("default"),
    extra_agents = hyperliquid:::parse_extra_agents(fixture_extra_agents()),
    active_asset_data = hyperliquid:::parse_active_asset_data(fixture_active_asset_data(), "BTC", ADDR),
    server_time = hyperliquid:::parse_server_time(fixture_exchange_status_time())
  )
  empty <- list(
    user_abstraction = hyperliquid:::empty_dt_user_abstraction(),
    extra_agents = hyperliquid:::empty_dt_extra_agents(),
    active_asset_data = hyperliquid:::empty_dt_active_asset_data(),
    server_time = hyperliquid:::empty_dt_server_time()
  )
  for (nm in names(populated)) {
    expect_s3_class(empty[[nm]], "data.table")
    expect_identical(nrow(empty[[nm]]), 0L, label = nm)
    expect_identical(names(empty[[nm]]), names(populated[[nm]]), label = paste(nm, "names"))
    expect_identical(
      vapply(empty[[nm]], function(x) class(x)[1L], ""),
      vapply(populated[[nm]], function(x) class(x)[1L], ""),
      label = paste(nm, "types")
    )
    expect_false(any(vapply(empty[[nm]], is.list, logical(1L))), label = paste(nm, "list column"))
  }
  expect_identical(lubridate::tz(empty$extra_agents$valid_until), "UTC")
  expect_identical(lubridate::tz(empty$server_time$time), "UTC")
})

# ---- the methods: what is posted, and that nothing is signed --------------------

test_that("get_user_abstraction posts only the type and the lowercase address", {
  state <- local_serving(fixture_user_abstraction())
  client <- hyperliquid:::HyperliquidAccount$new(keys = no_key())
  dt <- client$get_user_abstraction("0x00000000000000000000000000000000000000A1")
  expect_identical(dt$abstraction, "unifiedAccount")
  expect_identical(state$n, 1L)
  expect_identical(state$paths, "/info")
  expect_identical(
    state$bodies[[1L]],
    list(type = "userAbstraction", user = "0x00000000000000000000000000000000000000a1")
  )
})

test_that("get_user_abstraction raises on an unknown mode string", {
  local_serving("somethingNew")
  client <- hyperliquid:::HyperliquidAccount$new(keys = no_key())
  expect_shape_error(client$get_user_abstraction(ADDR), "userAbstraction")
})

test_that("get_extra_agents posts the account address and returns the wallets", {
  state <- local_serving(fixture_extra_agents())
  client <- hyperliquid:::HyperliquidAccount$new(keys = no_key())
  dt <- client$get_extra_agents(ADDR)
  expect_identical(nrow(dt), 2L)
  expect_identical(state$bodies[[1L]], list(type = "extraAgents", user = ADDR))
  expect_identical(state$paths, "/info")
})

test_that("get_extra_agents returns a zero-row typed table for an account with no wallet", {
  local_serving(list())
  client <- hyperliquid:::HyperliquidAccount$new(keys = no_key())
  dt <- client$get_extra_agents(ADDR)
  expect_identical(nrow(dt), 0L)
  expect_identical(names(dt), c("agent_address", "name", "valid_until"))
})

test_that("get_extra_agents raises on a null reply rather than reading it as no wallet", {
  local_serving(NULL)
  client <- hyperliquid:::HyperliquidAccount$new(keys = no_key())
  expect_shape_error(client$get_extra_agents(ADDR), "extraAgents")
})

test_that("get_active_asset_data posts the address and the coin and parses the leverage", {
  state <- local_serving(fixture_active_asset_data(type = "isolated", value = 3, raw_usd = "0.0"))
  client <- hyperliquid:::HyperliquidAccount$new(keys = no_key())
  dt <- client$get_active_asset_data(ADDR, "BTC")
  expect_identical(state$bodies[[1L]], list(type = "activeAssetData", user = ADDR, coin = "BTC"))
  expect_identical(dt$leverage_type, "isolated")
  expect_identical(dt$leverage_value, 3)
})

test_that("get_active_asset_data raises when the reply is about another coin or account", {
  local_serving(fixture_active_asset_data(coin = "ETH"))
  client <- hyperliquid:::HyperliquidAccount$new(keys = no_key())
  expect_shape_error(client$get_active_asset_data(ADDR, "BTC"), "activeAssetData")

  other <- fixture_active_asset_data()
  other$user <- "0x0000000000000000000000000000000000000002"
  local_serving(other)
  expect_shape_error(client$get_active_asset_data(ADDR, "BTC"), "activeAssetData")
})

test_that("get_active_asset_data refuses an empty coin and a bad address before any request", {
  state <- local_serving(fixture_active_asset_data())
  client <- hyperliquid:::HyperliquidAccount$new(keys = no_key())
  expect_error(client$get_active_asset_data(ADDR, ""), class = "hyperliquid_validation_error")
  expect_error(client$get_active_asset_data("0x12", "BTC"), class = "hyperliquid_validation_error")
  expect_identical(state$n, 0L)
})

test_that("a flat coin on isolated margin is visible although the positions read is empty", {
  # The case the new read exists for: no position held, yet the coin is set to
  # isolated. The positions read cannot show it; the per-coin read can.
  httr2::local_mocked_responses(function(req) {
    body <- posted_body(req)
    if (identical(body$type, "clearinghouseState")) {
      return(mk_json_response(list(assetPositions = list())))
    }
    return(mk_json_response(fixture_active_asset_data(type = "isolated", value = 5, raw_usd = "0.0")))
  })
  client <- hyperliquid:::HyperliquidAccount$new(keys = no_key())
  expect_identical(nrow(client$get_positions(ADDR)), 0L)
  expect_identical(client$get_active_asset_data(ADDR, "BTC")$leverage_type, "isolated")
})

test_that("get_server_time posts exchangeStatus and returns the venue's time", {
  state <- local_serving(fixture_exchange_status_time())
  client <- hyperliquid:::HyperliquidMarketData$new(keys = no_key())
  dt <- client$get_server_time()
  expect_identical(state$bodies[[1L]], list(type = "exchangeStatus"))
  expect_s3_class(dt$time, "POSIXct")
  expect_equal(as.numeric(dt$time), 1780809634.22)
})

test_that("get_server_time raises a classed error on a reply without a time", {
  local_serving(list(specialStatuses = NULL))
  client <- hyperliquid:::HyperliquidMarketData$new(keys = no_key())
  expect_shape_error(client$get_server_time(), "exchangeStatus")
  # The existing get_exchange_status() is untouched: it still has no classed
  # error for this reply and stops on its own column contract instead.
  err <- tryCatch(client$get_exchange_status(), error = function(e) e)
  expect_s3_class(err, "error")
  expect_false(inherits(err, "hyperliquid_response_shape_error"))
})

test_that("the four reads sign nothing and need no key, also on a trading-only client", {
  throwaway <- paste0("0x", paste(sprintf("%02x", as.integer(openssl::rand_bytes(32L))), collapse = ""))
  master <- tolower(ethsign::eth_address(paste0(
    "0x",
    paste(sprintf("%02x", as.integer(openssl::rand_bytes(32L))), collapse = "")
  )))
  keys <- hyperliquid::get_api_keys(private_key = throwaway, account_address = master)
  state <- new.env()
  state$bodies <- list()
  httr2::local_mocked_responses(function(req) {
    state$bodies[[length(state$bodies) + 1L]] <- posted_body(req)
    type <- state$bodies[[length(state$bodies)]]$type
    reply <- list(
      userAbstraction = fixture_user_abstraction(),
      extraAgents = fixture_extra_agents(),
      activeAssetData = fixture_active_asset_data(),
      exchangeStatus = fixture_exchange_status_time()
    )[[type]]
    return(mk_json_response(reply))
  })
  account <- hyperliquid:::HyperliquidAccount$new(keys = keys, trading_only = TRUE)
  market <- hyperliquid:::HyperliquidMarketData$new(keys = keys, trading_only = TRUE)
  account$get_user_abstraction(ADDR)
  account$get_extra_agents(ADDR)
  account$get_active_asset_data(ADDR, "BTC")
  market$get_server_time()
  expect_length(state$bodies, 4L)
  for (body in state$bodies) {
    expect_false(any(c("action", "nonce", "signature", "vaultAddress", "expiresAfter") %in% names(body)))
    expect_true(all(names(body) %in% c("type", "user", "coin")))
  }

  # And with no key at all.
  no_key_account <- hyperliquid:::HyperliquidAccount$new(keys = no_key())
  expect_identical(no_key_account$get_user_abstraction(ADDR)$abstraction, "unifiedAccount")
})

test_that("the readiness reads round-trip through the shared mock router", {
  connectcore::local_mock_api(.mock_routes)
  account <- hyperliquid:::HyperliquidAccount$new(keys = no_key())
  market <- hyperliquid:::HyperliquidMarketData$new(keys = no_key())
  expect_identical(account$get_user_abstraction(ADDR)$abstraction, "unifiedAccount")
  expect_identical(nrow(account$get_extra_agents(ADDR)), 2L)
  expect_identical(account$get_active_asset_data(ADDR, "BTC")$leverage_value, 5)
  expect_s3_class(market$get_server_time()$time, "POSIXct")
})

test_that("the readiness reads resolve to the same table in async mode and reject on a bad reply", {
  connectcore::local_mock_api(.mock_routes)
  sync <- hyperliquid:::HyperliquidAccount$new(keys = no_key())$get_extra_agents(ADDR)
  promise <- hyperliquid:::HyperliquidAccount$new(keys = no_key(), async = TRUE)$get_extra_agents(ADDR)
  expect_true(promises::is.promise(promise))
  out <- new.env(parent = emptyenv())
  promises::then(promise, function(v) out$value <- v)
  while (!later::loop_empty()) {
    later::run_now()
  }
  expect_identical(out$value, sync)

  local_serving("nonsense")
  bad <- hyperliquid:::HyperliquidAccount$new(keys = no_key(), async = TRUE)$get_user_abstraction(ADDR)
  caught <- new.env(parent = emptyenv())
  promises::catch(bad, function(e) caught$error <- e)
  while (!later::loop_empty()) {
    later::run_now()
  }
  expect_s3_class(caught$error, "hyperliquid_response_shape_error")
})

# ---- the metadata refresh ------------------------------------------------------

meta_reply <- function(coins) {
  return(list(
    universe = lapply(coins, function(nm) list(name = nm, szDecimals = 5, maxLeverage = 40))
  ))
}

spot_meta_reply <- function() {
  return(list(
    tokens = list(list(name = "USDC", index = 0, szDecimals = 8)),
    universe = list()
  ))
}

test_that("refresh_meta is public and re-reads the symbol and asset map on demand", {
  state <- new.env()
  state$coins <- c("BTC", "ETH")
  state$n <- 0L
  httr2::local_mocked_responses(function(req) {
    state$n <- state$n + 1L
    body <- posted_body(req)
    if (identical(body$type, "meta")) {
      return(mk_json_response(meta_reply(state$coins)))
    }
    return(mk_json_response(spot_meta_reply()))
  })

  client <- hyperliquid:::HyperliquidAccount$new(keys = no_key())
  expect_true("refresh_meta" %in% names(hyperliquid::HyperliquidBase$public_methods))
  expect_true(is.function(client$refresh_meta))

  # The first resolve fetches once (meta and spotMeta) and caches.
  expect_identical(client$name_to_asset("ETH"), 1L)
  expect_identical(state$n, 2L)
  client$name_to_asset("BTC")
  expect_identical(state$n, 2L)

  # A coin listed after the cache was built is unknown until it is refreshed.
  state$coins <- c("BTC", "ETH", "NEW")
  expect_error(client$name_to_asset("NEW"), class = "hyperliquid_validation_error")
  expect_identical(state$n, 2L)
  returned <- withVisible(client$refresh_meta())
  expect_false(returned$visible)
  expect_identical(state$n, 4L)
  expect_identical(client$name_to_asset("NEW"), 2L)
  expect_identical(state$n, 4L)
})

test_that("a failed refresh_meta raises and leaves the cached map intact", {
  state <- new.env()
  state$fail <- FALSE
  httr2::local_mocked_responses(function(req) {
    body <- posted_body(req)
    if (isTRUE(state$fail)) {
      return(httr2::response(status_code = 503L, body = charToRaw("down")))
    }
    if (identical(body$type, "meta")) {
      return(mk_json_response(meta_reply(c("BTC"))))
    }
    return(mk_json_response(spot_meta_reply()))
  })
  client <- hyperliquid:::HyperliquidAccount$new(keys = no_key())
  expect_identical(client$name_to_asset("BTC"), 0L)
  state$fail <- TRUE
  expect_error(client$refresh_meta(), class = "hyperliquid_api_error")
  # The map read before the failed refresh still resolves, with no new request.
  state$fail <- FALSE
  expect_identical(client$name_to_asset("BTC"), 0L)
})

# A client that has read a good map (BTC, ETH and one spot pair), then is served
# `meta` / `spotMeta` replies chosen by the test.
spot_with_pair <- function() {
  return(list(
    tokens = list(
      list(name = "USDC", index = 0, szDecimals = 8),
      list(name = "HYPE", index = 1, szDecimals = 2)
    ),
    universe = list(list(name = "@1", index = 0, tokens = list(1, 0)))
  ))
}

spot_with_universe <- function(universe) {
  return(list(tokens = spot_with_pair()$tokens, universe = universe))
}

local_refreshing_client <- function(frame = parent.frame()) {
  state <- new.env()
  state$meta <- meta_reply(c("BTC", "ETH"))
  state$spot <- spot_with_pair()
  state$n <- 0L
  httr2::local_mocked_responses(
    function(req) {
      state$n <- state$n + 1L
      if (identical(posted_body(req)$type, "meta")) {
        return(mk_json_response(state$meta))
      }
      return(mk_json_response(state$spot))
    },
    env = frame
  )
  state$client <- hyperliquid:::HyperliquidAccount$new(keys = no_key())
  expect_identical(state$client$name_to_asset("ETH"), 1L)
  expect_identical(state$client$name_to_asset("@1"), 10000L)
  return(state)
}

expect_map_kept <- function(state) {
  before <- state$n
  expect_identical(state$client$name_to_asset("BTC"), 0L)
  expect_identical(state$client$name_to_asset("ETH"), 1L)
  expect_identical(state$client$name_to_asset("@1"), 10000L)
  expect_identical(state$n, before)
  return(invisible(NULL))
}

test_that("a meta reply of the wrong shape raises a classed error and keeps the cached map", {
  bad_meta <- list(
    no_universe = list(other = list()),
    empty_universe = list(universe = list()),
    universe_not_array = list(universe = list(name = "BTC", szDecimals = 5)),
    top_level_array = list(),
    no_name = list(universe = list(list(szDecimals = 5))),
    name_not_string = list(universe = list(list(name = 7, szDecimals = 5))),
    empty_name = list(universe = list(list(name = "", szDecimals = 5))),
    no_sz_decimals = list(universe = list(list(name = "BTC"))),
    fractional_sz_decimals = list(universe = list(list(name = "BTC", szDecimals = 2.5))),
    negative_sz_decimals = list(universe = list(list(name = "BTC", szDecimals = -1))),
    string_sz_decimals = list(universe = list(list(name = "BTC", szDecimals = "5")))
  )
  for (case in names(bad_meta)) {
    state <- local_refreshing_client()
    state$meta <- bad_meta[[case]]
    err <- tryCatch(state$client$refresh_meta(), error = function(e) e)
    expect_s3_class(err, "hyperliquid_response_shape_error")
    expect_identical(err[["request_type"]], "meta")
    expect_map_kept(state)
  }
})

test_that("a spotMeta reply of the wrong shape raises a classed error and keeps the cached map", {
  bad_spot <- list(
    no_tokens = list(universe = list()),
    no_universe = list(tokens = list()),
    tokens_not_array = list(tokens = list(name = "USDC"), universe = list()),
    token_without_index = list(tokens = list(list(name = "USDC", szDecimals = 8)), universe = list()),
    token_without_sz_decimals = list(tokens = list(list(name = "USDC", index = 0)), universe = list()),
    pair_with_one_token = spot_with_universe(
      list(list(name = "@1", index = 0, tokens = list(1)))
    ),
    pair_with_string_token = spot_with_universe(
      list(list(name = "@1", index = 0, tokens = list(1, "0")))
    ),
    pair_without_name = spot_with_universe(
      list(list(index = 0, tokens = list(1, 0)))
    ),
    pair_with_string_index = spot_with_universe(
      list(list(name = "@1", index = "0", tokens = list(1, 0)))
    )
  )
  for (case in names(bad_spot)) {
    state <- local_refreshing_client()
    state$spot <- bad_spot[[case]]
    err <- tryCatch(state$client$refresh_meta(), error = function(e) e)
    expect_s3_class(err, "hyperliquid_response_shape_error")
    expect_identical(err[["request_type"]], "spotMeta")
    expect_map_kept(state)
  }
})

test_that("a refresh whose spot universe is empty is refused while spot assets are cached", {
  state <- local_refreshing_client()
  state$spot <- list(tokens = list(), universe = list())
  expect_shape_error(state$client$refresh_meta(), "spotMeta")
  expect_map_kept(state)

  # A client that never held a spot asset may take an empty spot universe.
  plain <- local_refreshing_client()
  plain$spot <- list(tokens = list(), universe = list())
  fresh <- hyperliquid:::HyperliquidAccount$new(keys = no_key())
  expect_no_error(fresh$refresh_meta())
  expect_identical(fresh$name_to_asset("BTC"), 0L)
})

test_that("a refresh with a good reply after a bad one replaces the map", {
  state <- local_refreshing_client()
  state$meta <- list(universe = list())
  expect_shape_error(state$client$refresh_meta(), "meta")
  state$meta <- meta_reply(c("BTC", "ETH", "NEW"))
  expect_no_error(state$client$refresh_meta())
  expect_identical(state$client$name_to_asset("NEW"), 2L)
})

test_that("a first lazy fetch of a malformed reply raises and does not cache an empty map", {
  state <- new.env()
  state$meta <- list(universe = list())
  httr2::local_mocked_responses(function(req) {
    if (identical(posted_body(req)$type, "meta")) {
      return(mk_json_response(state$meta))
    }
    return(mk_json_response(spot_meta_reply()))
  })
  client <- hyperliquid:::HyperliquidAccount$new(keys = no_key())
  expect_shape_error(client$name_to_asset("BTC"), "meta")
  # Nothing was cached: once the venue answers properly the coin resolves.
  state$meta <- meta_reply("BTC")
  expect_identical(client$name_to_asset("BTC"), 0L)
})

test_that("a trading-only client can refresh its metadata, which signs nothing", {
  throwaway <- paste0("0x", paste(sprintf("%02x", as.integer(openssl::rand_bytes(32L))), collapse = ""))
  master <- tolower(ethsign::eth_address(paste0(
    "0x",
    paste(sprintf("%02x", as.integer(openssl::rand_bytes(32L))), collapse = "")
  )))
  keys <- hyperliquid::get_api_keys(private_key = throwaway, account_address = master)
  seen <- new.env()
  seen$types <- character(0)
  httr2::local_mocked_responses(function(req) {
    body <- posted_body(req)
    seen$types <- c(seen$types, body$type)
    if (identical(body$type, "meta")) {
      return(mk_json_response(meta_reply("BTC")))
    }
    return(mk_json_response(spot_meta_reply()))
  })
  client <- hyperliquid:::HyperliquidTrading$new(keys = keys, trading_only = TRUE)
  client$refresh_meta()
  expect_identical(seen$types, c("meta", "spotMeta"))
})

# ---- existing behaviour is unchanged ---------------------------------------------

test_that("every public method that existed before is still present on its class", {
  # The public methods of each client class as they stood before the readiness
  # reads were added; the new reads are additions and take nothing away.
  before <- list(
    HyperliquidBase = c("initialize", "refresh_meta", "name_to_asset", "name_to_coin", "sz_decimals"),
    HyperliquidAccount = c(
      "get_positions",
      "get_margin_summary",
      "get_spot_balances",
      "get_open_orders",
      "get_frontend_open_orders",
      "get_user_fills",
      "get_user_fills_by_time",
      "get_historical_orders",
      "get_user_funding",
      "get_user_non_funding_ledger_updates",
      "get_portfolio",
      "get_portfolio_volume",
      "get_user_fees",
      "get_user_volume",
      "get_user_rate_limit",
      "get_user_role",
      "get_sub_accounts",
      "get_order_status",
      "get_user_vault_equities"
    ),
    HyperliquidMarketData = c(
      "get_meta",
      "get_spot_meta",
      "get_spot_tokens",
      "get_meta_and_asset_ctxs",
      "get_spot_meta_and_asset_ctxs",
      "get_all_mids",
      "get_l2_book",
      "get_candles",
      "get_funding_history",
      "get_funding_history_raw",
      "get_predicted_fundings",
      "get_perp_dexs",
      "get_recent_trades",
      "get_exchange_status"
    )
  )
  classes <- list(
    HyperliquidBase = hyperliquid::HyperliquidBase,
    HyperliquidAccount = hyperliquid::HyperliquidAccount,
    HyperliquidMarketData = hyperliquid::HyperliquidMarketData
  )
  for (nm in names(before)) {
    generator <- classes[[nm]]
    present <- names(generator$public_methods)
    expect_true(all(before[[nm]] %in% present), label = paste(nm, "keeps its methods"))
  }
  expect_true(all(
    c("get_user_abstraction", "get_extra_agents", "get_active_asset_data") %in%
      names(hyperliquid::HyperliquidAccount$public_methods)
  ))
  expect_true("get_server_time" %in% names(hyperliquid::HyperliquidMarketData$public_methods))
})

test_that("the existing lenient reads still answer as before through the router", {
  connectcore::local_mock_api(.mock_routes)
  account <- hyperliquid:::HyperliquidAccount$new(keys = no_key())
  market <- hyperliquid:::HyperliquidMarketData$new(keys = no_key())
  expect_identical(account$get_user_role(ADDR)$role, "vault")
  expect_identical(nrow(account$get_positions(ADDR)), 2L)
  status <- market$get_exchange_status()
  expect_identical(nrow(status), 1L)
  expect_named(status, c("time", "special_statuses"))
})
