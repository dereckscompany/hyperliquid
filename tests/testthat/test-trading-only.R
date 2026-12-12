# Offline tests for the trading-key check (hyperliquid_assert_trading_key) and
# for the trading-only client (trading_only = TRUE), which refuses every
# transfer, send, withdrawal and other non-trading action. Every key is a
# throwaway generated inside this file from random bytes: no key is ever read
# from the environment or from disk, and no request ever leaves the process (the
# mocked transport counts requests and the refusal tests assert the count is
# zero).

source(testthat::test_path("fixtures-trading.R"))
source(testthat::test_path("fixtures-transfers.R"))
source(testthat::test_path("fixtures-staking.R"))

# ---- shared helpers ----------------------------------------------------------

# A fresh random 0x-prefixed 64-hex throwaway key.
throwaway_hex <- function() {
  return(paste0("0x", paste(sprintf("%02x", as.integer(openssl::rand_bytes(32L))), collapse = "")))
}

# Keys as get_api_keys() builds them: `signer_hex` signs for `account` (a 0x
# address, or NULL for none). The account address is always passed explicitly, so
# the environment (HYPERLIQUID_ACCOUNT_ADDRESS) can never leak into a test.
make_keys <- function(signer_hex, account = NULL) {
  if (is.null(account)) {
    account <- ""
  }
  return(hyperliquid::get_api_keys(private_key = signer_hex, account_address = account))
}

address_of <- function(hex) {
  return(tolower(ethsign::eth_address(hyperliquid:::normalise_private_key(hex))))
}

# A valid agent setup: the agent key signs for a different (master) address.
agent_keys <- function() {
  master_address <- address_of(throwaway_hex())
  return(make_keys(throwaway_hex(), account = master_address))
}

# A master setup: the key signs for its own address.
master_keys <- function() {
  hex <- throwaway_hex()
  return(make_keys(hex, account = address_of(hex)))
}

mk_resp <- function(data) {
  return(httr2::response(
    status_code = 200L,
    headers = list(`Content-Type` = "application/json"),
    body = charToRaw(as.character(jsonlite::toJSON(data, auto_unbox = TRUE, null = "null")))
  ))
}

decode_body <- function(req) {
  raw_body <- req$body$data
  body_txt <- as.character(raw_body)
  if (is.raw(raw_body)) {
    body_txt <- rawToChar(raw_body)
  }
  return(jsonlite::fromJSON(body_txt, simplifyVector = FALSE))
}

# Install a transport mock that counts every request and posts back `ack`. The
# returned environment's `n` is the number of requests that reached the mock and
# `posted` the last /exchange body.
local_counting_mock <- function(ack, frame = parent.frame()) {
  state <- new.env()
  state$n <- 0L
  state$posted <- NULL
  httr2::local_mocked_responses(
    function(req) {
      state$n <- state$n + 1L
      state$posted <- decode_body(req)
      return(mk_resp(ack))
    },
    env = frame
  )
  return(state)
}

# Pre-seed a tiny meta cache (BTC perp asset 0) so name_to_asset needs no network.
seed_meta <- function(client) {
  meta <- list(universe = list(list(name = "BTC", szDecimals = 5, maxLeverage = 40)))
  spot_meta <- list(
    tokens = list(
      list(name = "USDC", index = 0, szDecimals = 8),
      list(name = "PURR", index = 1, szDecimals = 0)
    ),
    universe = list(
      list(name = "PURR/USDC", index = 0, tokens = list(1, 0), isCanonical = TRUE)
    )
  )
  client$.__enclos_env__$private$.meta_cache <- hyperliquid:::build_asset_maps(meta, spot_meta)
  return(invisible(client))
}

ADDR_A <- "0x00000000000000000000000000000000000000a1"
ADDR_B <- "0x00000000000000000000000000000000000000b2"
TOKEN <- "PURR:0xc1fb593aeffbeb02f85e0308e9956a90"

# One valid call for each funds-moving method, as a function of a Transfers client.
transfer_calls <- list(
  usd_class_transfer = function(x) {
    return(x$usd_class_transfer(amount = 1, to_perp = TRUE))
  },
  usd_send = function(x) {
    return(x$usd_send(amount = 1, destination = ADDR_A))
  },
  spot_send = function(x) {
    return(x$spot_send(amount = 1, destination = ADDR_A, token = TOKEN))
  },
  withdraw = function(x) {
    return(x$withdraw(amount = 1, destination = ADDR_A))
  },
  send_asset = function(x) {
    return(x$send_asset(
      destination = ADDR_A,
      source_dex = "",
      destination_dex = "spot",
      token = TOKEN,
      amount = 1
    ))
  },
  sub_account_transfer = function(x) {
    return(x$sub_account_transfer(sub_account_user = ADDR_A, is_deposit = TRUE, usd = 1))
  },
  sub_account_spot_transfer = function(x) {
    return(x$sub_account_spot_transfer(
      sub_account_user = ADDR_A,
      is_deposit = TRUE,
      token = TOKEN,
      amount = 1
    ))
  },
  vault_transfer = function(x) {
    return(x$vault_transfer(vault_address = ADDR_B, is_deposit = TRUE, usd = 1))
  }
)

# ---- the key check -----------------------------------------------------------

test_that("a trading (agent) key whose address differs from the account passes", {
  signer_hex <- throwaway_hex()
  account <- address_of(throwaway_hex())
  keys <- make_keys(signer_hex, account = account)
  res <- hyperliquid_assert_trading_key(keys = keys)
  expect_s3_class(res, "data.table")
  expect_equal(nrow(res), 1L)
  expect_equal(names(res), c("signer_address", "account_address"))
  expect_equal(res$signer_address, address_of(signer_hex))
  expect_equal(res$account_address, account)
})

test_that("a key whose address equals the account's own address is refused", {
  keys <- master_keys()
  err <- expect_error(
    hyperliquid_assert_trading_key(keys = keys),
    class = "hyperliquid_trading_key_error"
  )
  expect_s3_class(err, "hyperliquid_error")
  expect_equal(err$reason, "signer_is_account")
  expect_equal(err$signer_address, err$account_address)
})

test_that("the comparison ignores the case of the configured account address", {
  hex <- throwaway_hex()
  upper <- paste0("0x", toupper(sub("^0x", "", address_of(hex))))
  expect_error(
    hyperliquid_assert_trading_key(keys = make_keys(hex, account = upper)),
    class = "hyperliquid_trading_key_error"
  )
})

test_that("the signer address is derived from the key, not read from wallet_address", {
  hex <- throwaway_hex()
  keys <- make_keys(hex, account = address_of(hex))
  keys$wallet_address <- address_of(throwaway_hex()) # stale / forged field
  err <- expect_error(
    hyperliquid_assert_trading_key(keys = keys),
    class = "hyperliquid_trading_key_error"
  )
  expect_equal(err$reason, "signer_is_account")
})

test_that("no configured account address fails closed", {
  keys <- make_keys(throwaway_hex(), account = NULL)
  err <- expect_error(
    hyperliquid_assert_trading_key(keys = keys),
    class = "hyperliquid_trading_key_error"
  )
  expect_equal(err$reason, "account_address_missing")
})

test_that("no private key fails closed", {
  keys <- list(private_key = NULL, account_address = ADDR_A, wallet_address = NULL)
  err <- expect_error(
    hyperliquid_assert_trading_key(keys = keys),
    class = "hyperliquid_trading_key_error"
  )
  expect_equal(err$reason, "no_key")
})

test_that("a malformed account address is a classed validation error, not a pass", {
  keys <- make_keys(throwaway_hex(), account = "not-an-address")
  expect_error(
    hyperliquid_assert_trading_key(keys = keys),
    class = "hyperliquid_validation_error"
  )
})

test_that("the check is local: it makes no request", {
  state <- local_counting_mock(list(status = "ok"))
  hyperliquid_assert_trading_key(keys = agent_keys())
  expect_error(
    hyperliquid_assert_trading_key(keys = master_keys()),
    class = "hyperliquid_trading_key_error"
  )
  expect_equal(state$n, 0L)
})

# ---- the constructor runs the key check --------------------------------------

test_that("a trading-only client refuses a master key at construction", {
  expect_error(
    hyperliquid::HyperliquidTrading$new(keys = master_keys(), trading_only = TRUE),
    class = "hyperliquid_trading_key_error"
  )
  expect_error(
    hyperliquid::HyperliquidTransfers$new(keys = master_keys(), trading_only = TRUE),
    class = "hyperliquid_trading_key_error"
  )
})

test_that("a trading-only client refuses a key with no account address at construction", {
  expect_error(
    hyperliquid::HyperliquidTrading$new(
      keys = make_keys(throwaway_hex(), account = NULL),
      trading_only = TRUE
    ),
    class = "hyperliquid_trading_key_error"
  )
})

test_that("a trading-only client accepts an agent key", {
  client <- hyperliquid::HyperliquidTrading$new(keys = agent_keys(), trading_only = TRUE)
  expect_true(client$trading_only)
})

# ---- inert for the existing (dry run, no key) configuration ------------------

test_that("trading_only defaults to FALSE and the default client is unchanged", {
  client <- hyperliquid::HyperliquidTrading$new(keys = agent_keys())
  expect_false(client$trading_only)
})

test_that("a default client built on a master key still constructs and still signs transfers", {
  keys <- master_keys()
  client <- hyperliquid::HyperliquidTransfers$new(keys = keys)
  expect_false(client$trading_only)
  state <- local_counting_mock(fixture_transfer_ack_body())
  res <- client$usd_send(amount = 1, destination = ADDR_A)
  expect_equal(state$n, 1L)
  expect_equal(state$posted$action$type, "usdSend")
  expect_equal(res$status, "ok")
})

test_that("a key-less client, as in dry run, constructs with and without trading_only", {
  keyless <- list(private_key = NULL, account_address = NULL, wallet_address = NULL)
  expect_false(hyperliquid::HyperliquidTrading$new(keys = keyless)$trading_only)
  expect_true(hyperliquid::HyperliquidTrading$new(keys = keyless, trading_only = TRUE)$trading_only)
})

test_that("read-only reads work on a trading-only client", {
  client <- hyperliquid::HyperliquidAccount$new(keys = agent_keys(), trading_only = TRUE)
  state <- local_counting_mock(list())
  client$get_open_orders(address = ADDR_A)
  expect_equal(state$n, 1L)
})

# ---- the funds-moving methods are refused ------------------------------------

test_that("the funds-moving constant is exactly the public methods of HyperliquidTransfers", {
  own <- setdiff(names(hyperliquid::HyperliquidTransfers$public_methods), "clone")
  expect_setequal(hyperliquid::HYPERLIQUID_FUNDS_MOVING_METHODS, own)
  expect_setequal(names(transfer_calls), own)
})

test_that("every funds-moving method of a trading-only Transfers client is refused", {
  state <- local_counting_mock(fixture_transfer_ack_body())
  client <- hyperliquid::HyperliquidTransfers$new(keys = agent_keys(), trading_only = TRUE)
  for (method in hyperliquid::HYPERLIQUID_FUNDS_MOVING_METHODS) {
    err <- expect_error(
      transfer_calls[[method]](client),
      class = "hyperliquid_funds_movement_refused",
      info = method
    )
    expect_s3_class(err, "hyperliquid_error")
    expect_true(nzchar(err$action_type), info = method)
  }
  expect_equal(state$n, 0L)
})

test_that("the refusal names the scheme: sub-account and vault moves are L1, the rest user-signed", {
  client <- hyperliquid::HyperliquidTransfers$new(keys = agent_keys(), trading_only = TRUE)
  l1 <- c("sub_account_transfer", "sub_account_spot_transfer", "vault_transfer")
  for (method in hyperliquid::HYPERLIQUID_FUNDS_MOVING_METHODS) {
    err <- expect_error(transfer_calls[[method]](client), class = "hyperliquid_funds_movement_refused")
    expected_scheme <- "user"
    if (method %in% l1) {
      expected_scheme <- "l1"
    }
    expect_equal(err$scheme, expected_scheme, info = method)
  }
  err <- expect_error(
    client$sub_account_transfer(sub_account_user = ADDR_A, is_deposit = TRUE, usd = 1),
    class = "hyperliquid_funds_movement_refused"
  )
  expect_equal(err$action_type, "subAccountTransfer")
})

test_that("a refusal happens before the key is used: a key-less trading-only client also refuses", {
  keyless <- list(private_key = NULL, account_address = NULL, wallet_address = NULL)
  client <- hyperliquid::HyperliquidTransfers$new(keys = keyless, trading_only = TRUE)
  expect_error(
    client$withdraw(amount = 1, destination = ADDR_A),
    class = "hyperliquid_funds_movement_refused"
  )
})

test_that("an async trading-only client refuses a transfer immediately and sends nothing", {
  state <- local_counting_mock(fixture_transfer_ack_body())
  client <- hyperliquid::HyperliquidTransfers$new(
    keys = agent_keys(),
    async = TRUE,
    trading_only = TRUE
  )
  expect_error(
    client$withdraw(amount = 1, destination = ADDR_A),
    class = "hyperliquid_funds_movement_refused"
  )
  expect_equal(state$n, 0L)
})

test_that("every user-signed action is refused, not only the transfers", {
  state <- local_counting_mock(fixture_action_default())
  keys <- agent_keys()
  trading <- hyperliquid::HyperliquidTrading$new(keys = keys, trading_only = TRUE)
  staking <- hyperliquid::HyperliquidStaking$new(keys = keys, trading_only = TRUE)
  expect_error(trading$approve_agent(), class = "hyperliquid_funds_movement_refused")
  expect_error(
    trading$approve_builder_fee(builder = ADDR_A, max_fee_rate = "0.001%"),
    class = "hyperliquid_funds_movement_refused"
  )
  expect_error(
    staking$token_delegate(validator = ADDR_A, wei = 1000),
    class = "hyperliquid_funds_movement_refused"
  )
  expect_equal(state$n, 0L)
})

test_that("an L1 action type that is not on the allow-list fails closed", {
  state <- local_counting_mock(fixture_action_default())
  client <- hyperliquid::HyperliquidTrading$new(keys = agent_keys(), trading_only = TRUE)
  submit_l1 <- client$.__enclos_env__$private$.submit_l1
  err <- expect_error(
    submit_l1(list(type = "someFutureTransfer")),
    class = "hyperliquid_funds_movement_refused"
  )
  expect_equal(err$action_type, "someFutureTransfer")
  expect_error(
    submit_l1(list(no_type_at_all = TRUE)),
    class = "hyperliquid_funds_movement_refused"
  )
  expect_equal(state$n, 0L)
})

test_that("no funds-moving action type is on the trading allow-list", {
  moving <- c(
    "usdClassTransfer",
    "usdSend",
    "spotSend",
    "withdraw3",
    "sendAsset",
    "subAccountTransfer",
    "subAccountSpotTransfer",
    "vaultTransfer",
    "approveAgent",
    "approveBuilderFee",
    "tokenDelegate"
  )
  expect_length(intersect(moving, hyperliquid:::HYPERLIQUID_TRADING_ACTION_TYPES), 0L)
})

# ---- trading still works on a trading-only client ----------------------------

test_that("a trading-only client still signs and posts orders, cancels and leverage", {
  client <- seed_meta(hyperliquid::HyperliquidTrading$new(keys = agent_keys(), trading_only = TRUE))

  state <- local_counting_mock(fixture_order_resting())
  res <- client$place_order(
    "BTC",
    is_buy = TRUE,
    size = 0.001,
    limit_price = 50000,
    order_type = list(limit = list(tif = "Gtc"))
  )
  expect_equal(state$posted$action$type, "order")
  expect_true(all(c("r", "s", "v") %in% names(state$posted$signature)))
  expect_equal(res$status, "resting")

  state <- local_counting_mock(fixture_cancel_success())
  client$cancel_order("BTC", order_id = 555)
  expect_equal(state$posted$action$type, "cancel")
  expect_true(all(c("r", "s", "v") %in% names(state$posted$signature)))

  state <- local_counting_mock(fixture_action_default())
  client$update_leverage("BTC", leverage = 3, is_cross = TRUE)
  expect_equal(state$posted$action$type, "updateLeverage")
  expect_true(all(c("r", "s", "v") %in% names(state$posted$signature)))
})

test_that("an order from a trading-only client is signed identically to a default client's", {
  keys <- agent_keys()
  default_client <- seed_meta(hyperliquid::HyperliquidTrading$new(keys = keys))
  only_client <- seed_meta(hyperliquid::HyperliquidTrading$new(keys = keys, trading_only = TRUE))
  place <- function(client) {
    state <- local_counting_mock(fixture_order_resting(), frame = environment())
    client$place_order(
      "BTC",
      is_buy = TRUE,
      size = 0.001,
      limit_price = 50000,
      order_type = list(limit = list(tif = "Gtc"))
    )
    return(state$posted)
  }
  a <- place(default_client)
  b <- place(only_client)
  expect_identical(a$action, b$action)
  expect_identical(names(a), names(b))
})
