# File: R/parse_readiness.R
# Strict parsers for the four read-only requests a live start gates on: the
# account's mode (`userAbstraction`), its approved trading wallets
# (`extraAgents`), the leverage and margin mode set for one coin
# (`activeAssetData`) and the venue's own clock (`exchangeStatus`). Each takes the
# raw parsed JSON (jsonlite::fromJSON(simplifyVector = FALSE) output) of one
# `/info` reply and returns ONE flat data.table.
#
# Unlike the lenient parsers of R/parse_account.R and R/parse_marketdata.R, which
# map an absent field to `NA`, these are strict: a missing field, a field of the
# wrong type, a value outside the documented set, or a reply about another
# account or coin raises a `hyperliquid_response_shape_error`. They never return
# a default for what they cannot read, because a program that gates a live start
# on the reply must fail closed. Fields are read by exact name (`[[`, never `$`,
# which partial-matches on a list).

#' Refuse an Unexpected Reply
#'
#' @param request_type The venue's `type` string of the request.
#' @param detail What was wrong with the reply, in words. Never the reply itself.
#' @return Never returns; raises a `hyperliquid_response_shape_error`.
#' @keywords internal
#' @noRd
shape_fail <- function(request_type, detail) {
  return(abort_hyperliquid_response_shape_error(
    paste0(
      "Unexpected '",
      request_type,
      "' reply from Hyperliquid: ",
      detail,
      ". Refusing to guess."
    ),
    request_type = request_type,
    detail = detail
  ))
}

#' Read a Required Field of a Reply Object by Exact Name
#'
#' @param x The parsed reply object (a named list).
#' @param field The field name.
#' @param request_type The venue's `type` string of the request.
#' @return The field's value; raises when `x` is not a named list or lacks the
#'   field.
#' @keywords internal
#' @noRd
strict_field <- function(x, field, request_type) {
  if (!is.list(x) || is.null(names(x)) || !field %in% names(x)) {
    shape_fail(request_type, paste0("no field '", field, "'"))
  }
  return(x[[field]])
}

#' Require a Scalar String
#'
#' @param x The value.
#' @param field The field name, for the message.
#' @param request_type The venue's `type` string of the request.
#' @param allow_empty Whether an empty string is acceptable.
#' @return `x`; raises unless it is a non-missing string of length one.
#' @keywords internal
#' @noRd
strict_string <- function(x, field, request_type, allow_empty = FALSE) {
  ok <- is.character(x) && length(x) == 1L && !is.na(x) && (allow_empty || nzchar(x))
  if (!ok) {
    shape_fail(request_type, paste0("field '", field, "' is not a string"))
  }
  return(x)
}

#' Require a Finite Scalar Number
#'
#' @param x The value (a JSON number).
#' @param field The field name, for the message.
#' @param request_type The venue's `type` string of the request.
#' @return `x`, as a double; raises unless it is a finite number of length one.
#' @keywords internal
#' @noRd
strict_number <- function(x, field, request_type) {
  if (!is.numeric(x) || length(x) != 1L || !is.finite(x)) {
    shape_fail(request_type, paste0("field '", field, "' is not a finite number"))
  }
  return(as.numeric(x))
}

#' Require a Number Sent as a Decimal String
#'
#' The venue sends prices as strings (`"4.4716"`). Anything else, including a
#' blank string, an exponent or a bare number, is refused.
#'
#' @param x The value.
#' @param field The field name, for the message.
#' @param request_type The venue's `type` string of the request.
#' @return The number as a double; raises unless `x` is a decimal string.
#' @keywords internal
#' @noRd
strict_numeric_string <- function(x, field, request_type) {
  if (!is.character(x) || length(x) != 1L || is.na(x) || !grepl("^-?[0-9]+(\\.[0-9]+)?$", x)) {
    shape_fail(request_type, paste0("field '", field, "' is not a decimal string"))
  }
  return(as.numeric(x))
}

#' Require a `0x` Address and Return it in Lower Case
#'
#' @param x The value.
#' @param field The field name, for the message.
#' @param request_type The venue's `type` string of the request.
#' @return The lowercase address; raises unless `x` is a `0x` address of 40 hex
#'   characters.
#' @keywords internal
#' @noRd
strict_address <- function(x, field, request_type) {
  x <- strict_string(x, field, request_type)
  if (!grepl("^0[xX][0-9a-fA-F]{40}$", x)) {
    shape_fail(request_type, paste0("field '", field, "' is not a 0x address"))
  }
  return(tolower(x))
}

#' Parse a `userAbstraction` Response: the Account's Mode
#'
#' The reply is a bare JSON string. It must be one of the strings in
#' `HYPERLIQUID_USER_ABSTRACTIONS`; the string is returned verbatim and is not
#' mapped to a mode name (the venue's pages do not say which string is the
#' "standard" mode).
#'
#' @param data The parsed `{type:"userAbstraction"}` response.
#' @return A single-row [data.table::data.table] with `abstraction`.
#' @keywords internal
#' @noRd
parse_user_abstraction <- function(data) {
  request_type <- "userAbstraction"
  strict_string(data, "<reply>", request_type)
  if (!data %in% HYPERLIQUID_USER_ABSTRACTIONS) {
    shape_fail(request_type, "the mode is not one of the documented values")
  }
  return(data.table::data.table(abstraction = data)[])
}

#' Parse an `extraAgents` Response: the Approved Trading Wallets
#'
#' One row per approved wallet. The reply is a JSON array of objects, each with
#' `address`, `name` and `validUntil` (epoch milliseconds). An empty array is the
#' one legitimate empty reply (no wallet approved) and gives a typed zero-row
#' table; a `null`, an object in place of the array, or any element that lacks a
#' field or has one of the wrong type raises.
#'
#' @param data The parsed `{type:"extraAgents"}` response.
#' @return A [data.table::data.table] with `agent_address`, `name`,
#'   `valid_until`; zero-row when no wallet is approved.
#' @keywords internal
#' @noRd
parse_extra_agents <- function(data) {
  request_type <- "extraAgents"
  if (!is.list(data) || !is.null(names(data))) {
    shape_fail(request_type, "the reply is not an array")
  }
  if (length(data) == 0L) {
    return(empty_dt_extra_agents())
  }
  rows <- lapply(data, function(agent) {
    valid_until <- strict_number(strict_field(agent, "validUntil", request_type), "validUntil", request_type)
    if (valid_until <= 0) {
      shape_fail(request_type, "field 'validUntil' is not a positive timestamp")
    }
    return(data.table::data.table(
      agent_address = strict_address(strict_field(agent, "address", request_type), "address", request_type),
      name = strict_string(strict_field(agent, "name", request_type), "name", request_type, allow_empty = TRUE),
      valid_until = connectcore::ms_to_datetime(valid_until)
    ))
  })
  return(data.table::rbindlist(rows)[])
}

#' Parse an `activeAssetData` Response: the Leverage and Margin Mode of One Coin
#'
#' One row. The reply must be about the account and the coin that were asked
#' for, and must carry the leverage object with a documented margin mode and a
#' whole leverage of at least one. `rawUsd` is documented only in the isolated
#' example; it is read when present (and must then be a decimal string) and is
#' `NA` when absent. The two-element `maxTradeSzs` and `availableToTrade` arrays
#' are not read: the venue's page does not say which element is which side.
#'
#' @param data The parsed `{type:"activeAssetData"}` response.
#' @param coin The coin that was requested.
#' @param address The lowercase account address that was requested.
#' @return A single-row [data.table::data.table] with `coin`, `leverage_type`,
#'   `leverage_value`, `leverage_raw_usd`, `mark_px`.
#' @keywords internal
#' @noRd
parse_active_asset_data <- function(data, coin, address) {
  request_type <- "activeAssetData"
  reply_user <- strict_address(strict_field(data, "user", request_type), "user", request_type)
  if (!identical(reply_user, tolower(address))) {
    shape_fail(request_type, "the reply is about a different account than the one asked for")
  }
  reply_coin <- strict_string(strict_field(data, "coin", request_type), "coin", request_type)
  if (!identical(reply_coin, coin)) {
    shape_fail(request_type, "the reply is about a different coin than the one asked for")
  }
  leverage <- strict_field(data, "leverage", request_type)
  leverage_type <- strict_string(strict_field(leverage, "type", request_type), "leverage.type", request_type)
  if (!leverage_type %in% HYPERLIQUID_MARGIN_MODES) {
    shape_fail(request_type, "the margin mode is not one of the documented values")
  }
  leverage_value <- strict_number(strict_field(leverage, "value", request_type), "leverage.value", request_type)
  if (leverage_value < 1 || leverage_value != floor(leverage_value)) {
    shape_fail(request_type, "the leverage is not a whole number of at least one")
  }
  leverage_raw_usd <- NA_real_
  if ("rawUsd" %in% names(leverage)) {
    leverage_raw_usd <- strict_numeric_string(leverage[["rawUsd"]], "leverage.rawUsd", request_type)
  }
  mark_px <- strict_numeric_string(strict_field(data, "markPx", request_type), "markPx", request_type)
  if (mark_px <= 0) {
    shape_fail(request_type, "field 'markPx' is not positive")
  }
  return(data.table::data.table(
    coin = reply_coin,
    leverage_type = leverage_type,
    leverage_value = leverage_value,
    leverage_raw_usd = leverage_raw_usd,
    mark_px = mark_px
  )[])
}

#' Parse an `exchangeStatus` Response: the Venue's Clock
#'
#' One row carrying the venue's time from the reply's `time` field (epoch
#' milliseconds). The reply's `specialStatuses` is not read here. The lenient
#' `parse_exchange_status()` is unchanged.
#'
#' @param data The parsed `{type:"exchangeStatus"}` response.
#' @return A single-row [data.table::data.table] with `time`.
#' @keywords internal
#' @noRd
parse_server_time <- function(data) {
  request_type <- "exchangeStatus"
  time_ms <- strict_number(strict_field(data, "time", request_type), "time", request_type)
  if (time_ms <= 0) {
    shape_fail(request_type, "field 'time' is not a positive timestamp")
  }
  return(data.table::data.table(time = connectcore::ms_to_datetime(time_ms))[])
}
