-- lib.http — the client side of `kwik.http.request`.
--
-- The host owns the socket; this module owns the conventions: a JSON body is
-- encoded from a table, the default Content-Type is set, and a response is
-- decoded back into a table. Errors stay (nil, message) so callers can decide
-- whether a network failure is fatal for them.

local M = {}

M.DEFAULT_TIMEOUT = 30

-- request(method, url, opts) -> response | nil, err
--
-- opts.body    — a table (JSON-encoded, Content-Type application/json) or a
--                string (sent verbatim).
-- opts.headers — table of header name -> value.
-- opts.timeout — seconds.
--
-- response = { status=<number>, ok=<bool>, body=<string>, headers=<table> }.
-- A non-2xx status is a response, not an error, so the caller can read the
-- body the endpoint sent with it.
function M.request(method, url, opts)
  opts = opts or {}

  local req = { headers = opts.headers or {} }
  if opts.body ~= nil then
    if type(opts.body) == "table" then
      local encoded, err = kwik.json_encode(opts.body)
      if not encoded then
        return nil, tostring(err)
      end
      req.body = encoded
      if req.headers["Content-Type"] == nil then
        req.headers["Content-Type"] = "application/json"
      end
    else
      req.body = tostring(opts.body)
    end
  end
  if opts.timeout then
    req.timeout = opts.timeout
  end

  return kwik.http.request(method, url, req)
end

-- post_json(url, value, opts) -> response | nil, err
function M.post_json(url, value, opts)
  opts = opts or {}
  opts.body = value
  return M.request("POST", url, opts)
end

-- decode(response) -> value | nil, err
--
-- Decodes a response body as JSON. A missing or empty body is an error, because
-- every caller here expects the endpoint's JSON object.
function M.decode(response)
  if response == nil then
    return nil, "no response"
  end
  local body = response.body
  if body == nil or body == "" then
    return nil, "empty response body"
  end
  local value, err = kwik.json_decode(body)
  if value == nil then
    return nil, tostring(err)
  end
  return value
end

return M
