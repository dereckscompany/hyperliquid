# File: R/meta.R
# Lazy exchange-metadata helpers: build the coin/name/asset lookup tables from
# the raw `meta` + `spotMeta` responses and resolve names to assets. The R6
# wiring (.ensure_meta / refresh_meta / resolvers) lives on HyperliquidBase;
# these are the pure functions it delegates to.

#' Require a Whole, Non-Negative Count in a Metadata Reply
#'
#' @param x The value (a JSON number).
#' @param field The field name, for the message.
#' @param request_type The venue's `type` string of the request.
#' @return `x`; raises a `hyperliquid_response_shape_error` unless it is a finite
#'   whole number of at least zero.
#' @keywords internal
#' @noRd
strict_count <- function(x, field, request_type) {
  value <- strict_number(x, field, request_type)
  if (value < 0 || value != floor(value)) {
    shape_fail(request_type, paste0("field '", field, "' is not a whole number of at least zero"))
  }
  return(x)
}

#' Require a JSON Array in a Metadata Reply
#'
#' @param x The value.
#' @param field The field name, for the message.
#' @param request_type The venue's `type` string of the request.
#' @return `x`; raises a `hyperliquid_response_shape_error` unless it is a JSON
#'   array (an unnamed list, possibly empty).
#' @keywords internal
#' @noRd
strict_array <- function(x, field, request_type) {
  if (!is.list(x) || !is.null(names(x))) {
    shape_fail(request_type, paste0("field '", field, "' is not an array"))
  }
  return(x)
}

#' Refuse a Metadata Reply that is Not the Documented Shape
#'
#' Checks the two replies `.fetch_meta_maps()` is about to turn into the cached
#' symbol and asset map, so that a reply of the wrong shape raises a
#' `hyperliquid_response_shape_error` instead of silently becoming an empty map.
#' The `meta` reply must carry a non-empty `universe` of perps, each with a
#' non-empty `name` and a whole `szDecimals`. The `spotMeta` reply must carry a
#' `tokens` array (each with a whole `index`, a `name` and a whole `szDecimals`)
#' and a `universe` array (each with a `name`, a whole `index` and two whole
#' `tokens`); the spot arrays may be empty, which is a venue with no spot pairs.
#' Whether each pair's token indices appear in `tokens` is not checked.
#'
#' @param meta The parsed `{type:"meta"}` response.
#' @param spot_meta The parsed `{type:"spotMeta"}` response.
#' @return `TRUE`, invisibly; raises a `hyperliquid_response_shape_error` on any
#'   other shape.
#' @keywords internal
#' @noRd
validate_meta_replies <- function(meta, spot_meta) {
  universe <- strict_array(strict_field(meta, "universe", "meta"), "universe", "meta")
  if (length(universe) == 0L) {
    shape_fail("meta", "field 'universe' is empty")
  }
  for (asset_info in universe) {
    strict_string(strict_field(asset_info, "name", "meta"), "universe.name", "meta")
    strict_count(strict_field(asset_info, "szDecimals", "meta"), "universe.szDecimals", "meta")
  }

  tokens <- strict_array(strict_field(spot_meta, "tokens", "spotMeta"), "tokens", "spotMeta")
  for (token in tokens) {
    strict_count(strict_field(token, "index", "spotMeta"), "tokens.index", "spotMeta")
    strict_string(strict_field(token, "name", "spotMeta"), "tokens.name", "spotMeta")
    strict_count(strict_field(token, "szDecimals", "spotMeta"), "tokens.szDecimals", "spotMeta")
  }
  spot_universe <- strict_array(strict_field(spot_meta, "universe", "spotMeta"), "universe", "spotMeta")
  for (spot_info in spot_universe) {
    strict_string(strict_field(spot_info, "name", "spotMeta"), "universe.name", "spotMeta")
    strict_count(strict_field(spot_info, "index", "spotMeta"), "universe.index", "spotMeta")
    pair <- strict_array(strict_field(spot_info, "tokens", "spotMeta"), "universe.tokens", "spotMeta")
    if (length(pair) != 2L) {
      shape_fail("spotMeta", "a spot pair does not name exactly two tokens")
    }
    for (token_index in pair) {
      strict_count(token_index, "universe.tokens", "spotMeta")
    }
  }
  return(invisible(TRUE))
}

#' Build the Coin / Name / Asset Lookup Tables
#'
#' Mirrors the Python SDK's `Info.__init__` index logic to assemble three maps
#' from the parsed `meta` (perps) and `spotMeta` (spot) responses:
#' - `coin_to_asset`: canonical coin symbol -> integer asset id.
#' - `name_to_coin`: friendly name (and canonical name) -> canonical coin.
#' - `asset_to_sz_decimals`: asset id (as a string key) -> size decimals.
#'
#' Perps take their `meta$universe` index as the asset id (BTC = 0 on mainnet).
#' Spot assets start at `10000 + index`; the named base/quote pair (e.g.
#' `"HYPE/USDC"`) is aliased to the canonical coin (`"@107"`) when not already
#' present, and size decimals come from the base token. Builder-deployed (HIP-3)
#' perp dexes are out of scope for this phase (the original `""` dex only).
#'
#' @param meta (list) the parsed `{type:"meta"}` response (has `$universe`).
#' @param spot_meta (list) the parsed `{type:"spotMeta"}` response (has
#'   `$universe` and `$tokens`).
#' @return (list) named list with `coin_to_asset`, `name_to_coin`, and
#'   `asset_to_sz_decimals` (all named lists keyed as described).
#' @keywords internal
#' @noRd
build_asset_maps <- function(meta, spot_meta) {
  assert_args_build_asset_maps(meta, spot_meta)
  coin_to_asset <- list()
  name_to_coin <- list()
  asset_to_sz_decimals <- list()

  # Index spot tokens by their integer index for base/quote lookups.
  token_by_index <- list()
  for (token in spot_meta$tokens) {
    token_by_index[[as.character(token$index)]] <- token
  }

  # Spot assets start at 10000 + index.
  for (spot_info in spot_meta$universe) {
    asset <- spot_info$index + 10000L
    coin_to_asset[[spot_info$name]] <- asset
    name_to_coin[[spot_info$name]] <- spot_info$name
    base_info <- token_by_index[[as.character(spot_info$tokens[[1]])]]
    quote_info <- token_by_index[[as.character(spot_info$tokens[[2]])]]
    asset_to_sz_decimals[[as.character(asset)]] <- base_info$szDecimals
    pair_name <- paste0(base_info$name, "/", quote_info$name)
    if (is.null(name_to_coin[[pair_name]])) {
      name_to_coin[[pair_name]] <- spot_info$name
    }
  }

  # Perps: asset = index in meta$universe (original dex, offset 0).
  asset <- 0L
  for (asset_info in meta$universe) {
    coin_to_asset[[asset_info$name]] <- asset
    name_to_coin[[asset_info$name]] <- asset_info$name
    asset_to_sz_decimals[[as.character(asset)]] <- asset_info$szDecimals
    asset <- asset + 1L
  }

  return(assert_return_build_asset_maps(list(
    coin_to_asset = coin_to_asset,
    name_to_coin = name_to_coin,
    asset_to_sz_decimals = asset_to_sz_decimals
  )))
}

#' Resolve a Friendly Name to its Canonical Coin
#'
#' @param maps (list) the lookup tables from `build_asset_maps()`.
#' @param name (scalar<character>) a friendly name or canonical coin symbol.
#' @return (scalar<character>) the canonical coin symbol.
#' @importFrom rlang abort
#' @keywords internal
#' @noRd
meta_name_to_coin <- function(maps, name) {
  assert_args_meta_name_to_coin(maps, name)
  coin <- maps$name_to_coin[[name]]
  if (is.null(coin)) {
    abort_hyperliquid_validation_error(paste0(
      "Unknown coin/name: '",
      name,
      "'. Call refresh_meta() if it was newly listed."
    ))
  }
  return(assert_return_meta_name_to_coin(coin))
}

#' Resolve a Friendly Name to its Integer Asset Id
#'
#' @param maps (list) the lookup tables from `build_asset_maps()`.
#' @param name (scalar<character>) a friendly name or canonical coin symbol.
#' @return (scalar<count>) the integer asset id used in signed actions (an R
#'   integer for perps, a double for spot).
#' @keywords internal
#' @noRd
meta_name_to_asset <- function(maps, name) {
  assert_args_meta_name_to_asset(maps, name)
  coin <- meta_name_to_coin(maps, name)
  # Return not wired: the stale assert_scalar_double contract rejects integer
  # perp ids (see name_to_asset()). Corrected @return is `scalar<count>`.
  return(maps$coin_to_asset[[coin]])
}

#' Resolve an Asset Id to its Size Decimals
#'
#' @param maps (list) the lookup tables from `build_asset_maps()`.
#' @param asset (scalar<count>) an integer asset id (integer for perps, double
#'   for spot).
#' @return (scalar<count>) the asset's size decimals.
#' @importFrom rlang abort
#' @keywords internal
#' @noRd
meta_sz_decimals <- function(maps, asset) {
  # Neither contract is wired: the stale assert_scalar_double pair rejects the
  # integer `asset` id from name_to_asset() and the integer szDecimals that
  # arrives over live JSON. Corrected tags are `scalar<count>`.
  sz <- maps$asset_to_sz_decimals[[as.character(asset)]]
  if (is.null(sz)) {
    abort_hyperliquid_validation_error(paste0(
      "Unknown asset id: ",
      asset,
      ". Call refresh_meta() if it was newly listed."
    ))
  }
  return(sz)
}
