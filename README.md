
# hyperliquid

<!-- badges: start -->

[![Lifecycle:
experimental](https://img.shields.io/badge/lifecycle-experimental-orange.svg)](https://lifecycle.r-lib.org/articles/stages.html#experimental)
[![License:
MIT](https://img.shields.io/badge/license-MIT-blue.svg)](https://opensource.org/licenses/MIT)
[![R-CMD-check](https://github.com/dereckscompany/hyperliquid/actions/workflows/R-CMD-check.yaml/badge.svg)](https://github.com/dereckscompany/hyperliquid/actions/workflows/R-CMD-check.yaml)
<!-- badges: end -->

**Hyperliquid is a decentralised cryptocurrency exchange, and this
package is the R doorway to it.**

You call plain R functions to read live prices, place and manage
perpetual and spot trades, move funds, and stake, without hand-building
web requests or untangling the raw replies. Because a decentralised
exchange has no username and password, orders are authorised by signing
them with your Ethereum wallet key; this package does that signing
itself, in plain R with no compiled code, and checks it byte-for-byte
against the exchange’s own reference tools so a signature that leaves
your machine is provably correct. Every answer comes back as a tidy
table with consistent column names, and any request can run right away
or in the background so a slow call does not freeze your session. You
bring the wallet; the package handles the plumbing.

## Technical overview

R API wrapper to the [Hyperliquid](https://hyperliquid.xyz)
decentralised exchange supporting both synchronous and asynchronous
(promise based) operations. Provides R6 classes for market data,
perpetual and spot trading, account management, transfers, and staking.
Every typed method returns a flat `data.table` (with lossless `*_raw()`
siblings for byte-faithful archival). The `/exchange` endpoint is
authenticated by an Ethereum wallet signature, computed in **pure R**
via the companion [`ethsign`](https://github.com/dereckscompany/ethsign)
package (no compiled code) and verified byte-for-byte against the
official Hyperliquid SDKs.

## Design philosophy

- **One typed method, one `data.table`, no list columns — with a
  lossless escape hatch.** Every typed method returns a flat
  `data.table`; nested API objects are flattened into scalar columns,
  and heterogeneous rows are stacked with a discriminator column
  (`side`, `delta_type`, `status`, …). Where a byte-faithful archive
  needs the venue’s own records instead of a tidy table, a `*_raw()`
  sibling (e.g. `get_funding_history_raw()`) returns Hyperliquid’s
  parsed JSON untouched — decimal strings, field order, and
  null-vs-absent all preserved.
- **Sync and async.** Every method works in both modes. `async = TRUE`
  returns a [promise](https://rstudio.github.io/promises/); otherwise
  results are returned directly. There is a single sync/async branch
  point (`connectcore::then_or_now()`, which
  `hyperliquid_build_request()` delegates to).
- **Shared transport base via
  [github.com/dereckscompany/connectcore](https://github.com/dereckscompany/connectcore).**
  `HyperliquidBase` inherits `connectcore::RestClient` for credential
  storage, the sync/async perform function, and the overridable error
  seam (Hyperliquid’s two-failure-shape parser plugs into
  `.parse_envelope()`). The connector owns no transport: because
  Hyperliquid signs the request **body** (not the request), the
  pre-serialised, byte-exact signed JSON is routed through connectcore’s
  funnel as a raw body (`body_format = "raw"`), which sends it on the
  wire verbatim.
- **snake_case columns.** API `camelCase` fields become `snake_case`
  columns; prices and sizes are returned as numerics.
- **Pure-R Ethereum signing via
  [github.com/dereckscompany/ethsign](https://github.com/dereckscompany/ethsign).**
  secp256k1 ECDSA, Keccak-256, and EIP-712 come from our standalone
  pure-R `ethsign` package; the Hyperliquid-specific msgpack action hash
  lives here. No compiled code, and verified byte-identical to the test
  vectors of the official [Hyperliquid Python
  SDK](https://github.com/hyperliquid-dex/hyperliquid-python-sdk)
  (v0.24.0), which we used as the reference implementation.
- **One host, two paths.** The whole REST API lives behind one host:
  `/info` (public reads) and `/exchange` (signed writes). The network is
  chosen by an explicit `testnet` flag, never by URL sniffing, because
  the network changes the signature itself.

## Installation

``` r
renv::install("dereckscompany/hyperliquid")

# or, if you use remotes instead of renv:
# install.packages("remotes")
# remotes::install_github("dereckscompany/hyperliquid")
```

## Authentication

Public market-data and account reads (the `/info` endpoint) need no
credentials. Signed `/exchange` actions (trading, transfers, staking
writes) are authenticated by an **Ethereum wallet signature**:
Hyperliquid uses no API keys, only your wallet’s secp256k1 private key.

When you call a signed method, the package builds the action, hashes it,
and signs it **locally** with your key, then sends only the resulting
signature in the request body — your private key never leaves your
machine and is never transmitted to Hyperliquid. The low-level signing
primitives (secp256k1 ECDSA, Keccak-256, EIP-712) are factored into a
small standalone package,
[`ethsign`](https://github.com/dereckscompany/ethsign), which this
package builds on; read it if you want the mechanics or to reuse
Ethereum signing elsewhere. (This is not a cryptography library — it
just uses one.)

Store the key as an environment variable in `.Renviron`:

``` bash
HYPERLIQUID_PRIVATE_KEY="0x<64-hex-character-secp256k1-key>"
# Optional: the master account address when the key above is an AGENT (API)
# wallet approved to act on its behalf.
HYPERLIQUID_ACCOUNT_ADDRESS="0x<master-account-address>"
```

`get_api_keys()` reads those variables (and derives the wallet address
from the key):

``` r
box::use(hyperliquid[get_api_keys])

keys <- get_api_keys()
```

The **same key serves both networks**. The network is selected by the
explicit `testnet` flag at construction, not by the URL, because the
network changes the signature itself (the phantom-agent source and the
`hyperliquidChain` tag are part of what is signed):

``` r
# Sign and route against testnet
trading <- HyperliquidTrading$new(testnet = TRUE)
```

## Trading-only clients: the key check and the refusal of fund movements

A program that only trades should hold a **trading (agent) key**, not
the account’s own key, and should be unable to move funds at all. Two
things in this package enforce that, both with no network call.

**The key check.** `hyperliquid_assert_trading_key()` derives the
signer’s address from the private key and compares it with the
configured account address (`HYPERLIQUID_ACCOUNT_ADDRESS`). It refuses
when they are equal (the key is the account’s main key), and it also
refuses when it cannot tell: no key, or no account address configured. A
refusal is a `hyperliquid_trading_key_error` with a `reason` field. Call
it at program start, before any order. The example uses throwaway keys
generated on the spot:

``` r
box::use(
    hyperliquid[hyperliquid_assert_trading_key, HYPERLIQUID_FUNDS_MOVING_METHODS],
    openssl[rand_bytes]
)

throwaway_key <- function() paste0("0x", paste(sprintf("%02x", as.integer(rand_bytes(32L))), collapse = ""))
address_of <- function(key) ethsign::eth_address(key)

# An agent key acting for a different account: accepted.
agent <- get_api_keys(private_key = throwaway_key(), account_address = address_of(throwaway_key()))
hyperliquid_assert_trading_key(agent)

# A key acting for its own address: refused.
main_key <- throwaway_key()
main <- get_api_keys(private_key = main_key, account_address = address_of(main_key))
tryCatch(
    hyperliquid_assert_trading_key(main),
    hyperliquid_trading_key_error = function(e) cat("refused:", e$reason, "\n")
)
```

    #> refused: signer_is_account

**The refusal.** Build any client with `trading_only = TRUE` and it runs
that same check at construction (when a key is present) and refuses,
with a `hyperliquid_funds_movement_refused` error and before anything is
signed or sent, every action that is not a trading action: the
transfers, sends and withdrawal of `HyperliquidTransfers` (listed in
`HYPERLIQUID_FUNDS_MOVING_METHODS`, which includes the sub-account and
vault transfers) and every other user-signed action (`approve_agent()`,
`approve_builder_fee()`, `token_delegate()`). Orders, cancels, scheduled
cancels and leverage and isolated-margin settings are signed as usual.
The default, `trading_only = FALSE`, changes nothing.

``` r
transfers <- HyperliquidTransfers$new(keys = agent, trading_only = TRUE)
tryCatch(
    transfers$withdraw(amount = 1, destination = address_of(throwaway_key())),
    hyperliquid_funds_movement_refused = function(e) cat("refused:", e$action_type, "\n")
)
HYPERLIQUID_FUNDS_MOVING_METHODS
```

    #> refused: withdraw3 
    #> [1] "usd_class_transfer"        "usd_send"                 
    #> [3] "spot_send"                 "withdraw"                 
    #> [5] "send_asset"                "sub_account_transfer"     
    #> [7] "sub_account_spot_transfer" "vault_transfer"

What this does not do: it cannot show that the venue has approved the
key as an agent, or what the venue lets an agent sign (the official
client shows only how each action is signed). It stops calls made
through the public methods; code that reaches into an object’s private
environment is not stopped. The account holding only the capital the
program is meant to trade is what bounds the loss if a trading key
leaks.

## Disclaimer

This software is provided for educational and research purposes. Trading
cryptocurrency carries substantial risk, and you are solely responsible
for any orders, transfers, or withdrawals placed through this package.
Test against testnet (`testnet = TRUE`) before signing anything on
mainnet.

## Market Data (no auth)

`HyperliquidMarketData` covers every public `/info` read: perp and spot
metadata, asset contexts, mids, the L2 book, candles, funding, and
trades.

``` r
market <- HyperliquidMarketData$new()

# Perpetual universe metadata
market$get_meta()
```

    #>      name sz_decimals max_leverage margin_table_id only_isolated is_delisted
    #>    <char>       <num>        <num>           <num>        <lgcl>      <lgcl>
    #> 1:    BTC           5           40              56            NA       FALSE
    #> 2:    ETH           4           25              55            NA       FALSE
    #> 3:  MATIC           1           20              20            NA        TRUE
    #> 4:   HOOD           3           10              10          TRUE       FALSE
    #>    margin_mode
    #>         <char>
    #> 1:        <NA>
    #> 2:        <NA>
    #> 3:        <NA>
    #> 4:     noCross

``` r
# OHLCV candles over a time range (sorted ascending by open time)
market$get_candles(
  "BTC",
  interval = "1h",
  start = lubridate::now("UTC") - lubridate::days(1),
  end = lubridate::now("UTC")
)
```

    #>               datetime  open  high   low close   volume trades
    #>                 <POSc> <num> <num> <num> <num>    <num>  <num>
    #> 1: 2026-06-06 23:00:00 60516 60937 60511 60861 1167.722  15901
    #> 2: 2026-06-07 00:00:00 60860 60974 60714 60750 1293.435  15829
    #>             close_time interval   coin
    #>                 <POSc>   <char> <char>
    #> 1: 2026-06-06 23:59:59       1h    BTC
    #> 2: 2026-06-07 00:59:59       1h    BTC

``` r
# L2 order book: both sides stacked long, with a `side` discriminator
market$get_l2_book("BTC")
```

    #>      side level    px       sz     n
    #>    <char> <int> <num>    <num> <num>
    #> 1:    bid     1 61945  0.03164     3
    #> 2:    bid     2 61944  0.00085     4
    #> 3:    ask     1 61946 13.32523    39
    #> 4:    ask     2 61947  0.06724     6

``` r
# Funding history, raw: the venue's own records untouched — fundingRate/premium
# stay decimal strings and time stays epoch-ms, for a byte-faithful archive.
market$get_funding_history_raw(
  "BTC",
  start = lubridate::now("UTC") - lubridate::days(1)
)[[1]]
```

    #> $coin
    #> [1] "BTC"
    #> 
    #> $fundingRate
    #> [1] "0.0000034197"
    #> 
    #> $premium
    #> [1] "-0.0004726428"
    #> 
    #> $time
    #> [1] 1.780553e+12

## Account (no auth)

`HyperliquidAccount` reads the full state and history of any account
from `/info` by its address. No key is required; pass the address you
want to inspect (or let it default to your own wallet when a key is
set).

``` r
account <- HyperliquidAccount$new()
addr <- "0x0000000000000000000000000000000000000001"
```

``` r
# Open perpetual positions, one row per position
account$get_positions(addr)
```

    #>      coin      szi entry_px position_value unrealized_pnl return_on_equity
    #>    <char>    <num>    <num>          <num>          <num>            <num>
    #> 1:    BTC  0.61148 61699.10     37899.5304       171.7548            0.090
    #> 2:    ETH -0.37080  1606.85       595.6902         0.1306            0.005
    #>    leverage_type leverage_value liquidation_px margin_used
    #>           <char>          <num>          <num>       <num>
    #> 1:         cross             20             NA  1894.97652
    #> 2:         cross             20        6500000    29.78451

``` r
# Most recent fills
account$get_user_fills(addr)[, .(coin, side, px, sz, dir, closed_pnl, fee)]
```

    #>      coin   side       px    sz        dir closed_pnl   fee
    #>    <char> <char>    <num> <num>     <char>      <num> <num>
    #> 1:   IOTA    buy 0.045274   371  Open Long          0     0
    #> 2: PENDLE   sell 1.245300   253 Open Short          0     0

### Readiness reads

Four more `/info` reads give a program what it must know before it
trades on an account. Each signs nothing and needs only the account’s
address, and each is strict: a reply that is not the documented shape
raises a `hyperliquid_response_shape_error` and never yields a default,
so a program that gates a live start on them fails closed.

``` r
# The account's mode, verbatim from the venue (the package does not map it to a mode name)
account$get_user_abstraction(addr)

# The trading (agent) wallets the account has approved, and when each stops being valid
account$get_extra_agents(addr)

# The leverage and margin mode set for one coin, whether or not a position is held
account$get_active_asset_data(addr, "BTC")

# The venue's own clock, to compare with the local one
HyperliquidMarketData$new()$get_server_time()
```

    #>       abstraction
    #>            <char>
    #> 1: unifiedAccount
    #>                                 agent_address             name
    #>                                        <char>           <char>
    #> 1: 0x00000000000000000000000000000000000000a1 trading-wallet-a
    #> 2: 0x00000000000000000000000000000000000000b2 trading-wallet-b
    #>            valid_until
    #>                 <POSc>
    #> 1: 2026-06-21 00:00:00
    #> 2: 2026-07-02 13:46:40
    #>      coin leverage_type leverage_value leverage_raw_usd mark_px
    #>    <char>        <char>          <num>            <num>   <num>
    #> 1:    BTC         cross              5               NA   60000
    #>                   time
    #>                 <POSc>
    #> 1: 2026-06-07 05:20:34

The venue’s own pages document `userAbstraction` and `activeAssetData`;
they do not list `extraAgents` or `exchangeStatus` (the source of the
clock), which third-party references document, so the first read on a
real account is what settles those two. To re-read the symbol and asset
map after a new listing, call `refresh_meta()` on any client. It is
strict: a reply of the wrong shape (no `universe`, an empty one, a
malformed entry) raises a `hyperliquid_response_shape_error` and the
cached map is kept, as it is for a transport or HTTP failure.

## Trading (signed)

`HyperliquidTrading` places, modifies, and cancels orders. Every method
signs an `/exchange` action with your wallet key. The calls below run
against the mock; against the live API they would place and cancel real
orders.

``` r
trading <- HyperliquidTrading$new()
```

``` r
# A good-til-cancelled limit bid. Returns one row per resulting status.
order <- trading$place_order(
  "BTC",
  is_buy = TRUE,
  size = 0.001,
  limit_price = 50000,
  order_type = list(limit = list(tif = "Gtc"))
)
order[]
```

    #>     status      oid total_sz avg_px                                 error
    #>     <char>    <num>    <num>  <num>                                <char>
    #> 1: resting 77738308       NA     NA                                  <NA>
    #> 2:  filled 77747314     0.02 1891.4                                  <NA>
    #> 3:   error       NA       NA     NA Order must have minimum value of $10.

``` r
# Cancel a resting order by its order id
trading$cancel_order("BTC", order_id = 77738308)
```

    #>     status  error
    #>     <char> <char>
    #> 1: success   <NA>

## Transfers (signed)

`HyperliquidTransfers` moves collateral between the spot and perp
wallets, sends to other addresses, withdraws to the bridge, and moves
funds to sub-accounts and vaults.

``` r
transfers <- HyperliquidTransfers$new()
```

``` r
# Move $100 of USDC collateral from the spot wallet into the perp wallet
transfers$usd_class_transfer(100, to_perp = TRUE)
```

    #>    status response_type
    #>    <char>        <char>
    #> 1:     ok       default

## Staking (no auth to read)

`HyperliquidStaking` reads a delegator’s staking state and history, and
(with a key) delegates or undelegates the native token.

``` r
staking <- HyperliquidStaking$new()
staking$get_staking_summary("0x0000000000000000000000000000000000000010")
```

    #>    delegated undelegated total_pending_withdrawal n_pending_withdrawals
    #>        <num>       <num>                    <num>                 <int>
    #> 1:     50000           0                        0                     0

## Bulk Backfill

`hyperliquid_backfill_klines()` and `hyperliquid_backfill_funding()`
download history for many coins/intervals, writing to a CSV
incrementally so progress survives an interruption (re-running resumes
each series from its last stored row).

``` r
hyperliquid_backfill_klines(
  symbols = c("BTC", "ETH"),
  intervals = c("1d", "1h"),
  from = lubridate::as_datetime("2024-01-01", tz = "UTC"),
  file = "klines.csv"
)
```

A bundled sample dataset, `hyperliquid_ohlcv`, ships daily candles for
`"BTC"`, `"ETH"`, and `"SOL"` for examples:

``` r
head(hyperliquid_ohlcv)
```

    #>    symbol   datetime   open   high    low  close   volume trades
    #>    <char>     <POSc>  <num>  <num>  <num>  <num>    <num>  <num>
    #> 1:    BTC 2025-06-07 104245 105866 103792 105476 12188.04 150136
    #> 2:    BTC 2025-06-08 105476 106431 105024 105659 12537.01 150508
    #> 3:    BTC 2025-06-09 105659 111000 105269 110340 38937.19 365657
    #> 4:    BTC 2025-06-10 110341 110500 108409 110373 28095.43 318756
    #> 5:    BTC 2025-06-11 110373 110480 108069 108668 27049.51 308450
    #> 6:    BTC 2025-06-12 108667 108817 105600 105627 39646.83 426870

## Available Classes

| Class | Purpose | Auth |
|----|----|----|
| `HyperliquidMarketData` | perp/spot meta, asset contexts, mids, L2 book, candles, funding, trades | No |
| `HyperliquidAccount` | positions, margin, spot balances, orders, fills, ledgers, portfolio, fees | No |
| `HyperliquidTrading` | place / modify / cancel orders, market open/close, leverage, margin, approvals | Yes |
| `HyperliquidTransfers` | collateral class transfer, sends, withdrawals, sub-account and vault transfers | Yes |
| `HyperliquidStaking` | delegator summary, delegations, rewards, history, delegate / undelegate | Mixed |

## Asynchronous usage

The package is written around promises for non-blocking, event-loop use.
Pass `async = TRUE` to any class and its methods return a
[promise](https://rstudio.github.io/promises/) instead of a
`data.table`. Resolve it with `coro::async()` / `await()` for
sequential-looking code, and drive the event loop with
[later](https://r-lib.github.io/later/).

``` r
market_async <- HyperliquidMarketData$new(async = TRUE)

main <- coro$async(function() {
  mids <- await(market_async$get_all_mids())
  book <- await(market_async$get_l2_book("BTC"))

  print(mids)
  print(book)
  return(invisible(NULL))
})

main()

# Drain the event loop until every promise has resolved.
while (!later$loop_empty()) {
  later$run_now()
}
```

    #>      coin        mid
    #>    <char>      <num>
    #> 1:    BTC 61958.5000
    #> 2:    ETH  1605.4500
    #> 3:     @1     9.6738
    #>      side level    px       sz     n
    #>    <char> <int> <num>    <num> <num>
    #> 1:    bid     1 61945  0.03164     3
    #> 2:    bid     2 61944  0.00085     4
    #> 3:    ask     1 61946 13.32523    39
    #> 4:    ask     2 61947  0.06724     6

## Documentation

The rendered reference site is at
[dereckscompany.github.io/hyperliquid](https://dereckscompany.github.io/hyperliquid).

Three vignettes take a reader from a first call to a live testnet trade,
in this reading order:

1.  `vignette("getting-started", package = "hyperliquid")`: constructing
    a client, reading public market data and account state, and signing
    an `/exchange` order against the mock, in synchronous mode.
2.  `vignette("trading-strategies", package = "hyperliquid")`: the
    vocabulary of derivatives trading, building up to a market-neutral
    pairs trade, still against the mock.
3.  `vignette("live-testnet-walkthrough", package = "hyperliquid")`: a
    plain-language, chronological account of funding a wallet and
    placing a real, filled trade on the Hyperliquid testnet.

The full release history is in [`NEWS.md`](NEWS.md).

## Citation

Cite as: Mezquita, D. (2026). hyperliquid: API Wrapper to the
Hyperliquid Exchange. R package version 0.8.0.
<https://github.com/dereckscompany/hyperliquid>.

Author: Dereck Mezquita — [ORCID:
0000-0002-9307-6762](https://orcid.org/0000-0002-9307-6762)

## Licence

MIT © Dereck Mezquita
