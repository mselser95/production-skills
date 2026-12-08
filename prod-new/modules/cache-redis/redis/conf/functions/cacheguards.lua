#!lua name=cacheguards
-- cacheguards: the two atomic compares the cache-patterns contracts need, and nothing else.
-- Loaded by the `loader` user (bootstrap/load-functions.sh); the `app` user may only CALL the two
-- names below (ACL `+fcall|<name>`), never load, list, delete or replace a library, never EVAL.
-- Every redis.call here is checked against the CALLER's ACL, so the functions cannot reach a key
-- or a command the caller could not use directly. Every key is passed in KEYS (declared), none is
-- built from ARGV. Name the keys of one entry with ONE hash tag ({id}: value `app:v1:user:{42}`, lease
-- `app:v1:user:lease:{42}`) so they share a slot on a cluster. No loops, no unbounded work: the cost of a call is a handful of commands.

-- Canonical non-negative decimal: digits only, no leading zero (except "0" itself), at most 40 digits.
-- Versions compare by length, then byte-wise: exact for any size (a double loses precision past 2^53).
local function canonical(s)
  return type(s) == 'string' and #s >= 1 and #s <= 40 and string.find(s, '^%d+$') ~= nil
    and (#s == 1 or string.sub(s, 1, 1) ~= '0')
end

local function greater(a, b) -- a > b, both canonical
  if #a ~= #b then return #a > #b end
  return a > b
end

local function positive_ms(s)
  if not canonical(s) or #s > 15 then return nil end
  local n = tonumber(s)
  if n < 1 then return nil end
  return s
end

-- fill_if_lease KEYS[value_key, lease_key] ARGV[token, value, ttl_ms, release]
-- Stores `value` under value_key with a TTL ONLY IF lease_key still holds `token`.
-- release "1" also deletes the lease (a single-use lease: cache-aside, replicas, negative marker,
-- second-tier fill); "0" leaves it (the stampede lease, which expires by itself or is voided by the
-- writer's DEL of both keys). Returns 1 stored, 0 refused (lease gone, replaced or expired).
local function fill_if_lease(keys, args)
  if #keys ~= 2 or #args ~= 4 then return redis.error_reply('ERR fill_if_lease takes 2 keys and 4 args') end
  if keys[1] == keys[2] then return redis.error_reply('ERR value key and lease key must differ') end
  local token, value, ttl, release = args[1], args[2], args[3], args[4]
  if #token == 0 then return redis.error_reply('ERR empty token') end
  if not positive_ms(ttl) then return redis.error_reply('ERR ttl_ms must be a positive integer') end
  if release ~= '0' and release ~= '1' then return redis.error_reply('ERR release must be 0 or 1') end
  if redis.call('GET', keys[2]) ~= token then return 0 end
  redis.call('SET', keys[1], value, 'PX', ttl)
  if release == '1' then redis.call('DEL', keys[2]) end
  return 1
end

-- put_if_newer KEYS[key] ARGV[version, ttl_ms, mode, value?]
-- The entry is a hash {v = version, d = value}. A put whose version is LOWER than the stored one is
-- refused; an equal or higher one replaces it (the reference store does the same). mode "tombstone"
-- stores only {v}: it hides the old value from readers (no `d`) and still refuses an older fill.
-- Returns 1 stored, 0 refused. Absent key: always stored. The TTL is reset on every store.
local function put_if_newer(keys, args)
  if #keys ~= 1 then return redis.error_reply('ERR put_if_newer takes 1 key') end
  local version, ttl, mode = args[1], args[2], args[3]
  if not canonical(version) then return redis.error_reply('ERR version must be a canonical decimal') end
  if not positive_ms(ttl) then return redis.error_reply('ERR ttl_ms must be a positive integer') end
  if mode == 'value' then
    if #args ~= 4 then return redis.error_reply('ERR mode value needs the value') end
  elseif mode == 'tombstone' then
    if #args ~= 3 then return redis.error_reply('ERR mode tombstone takes no value') end
  else
    return redis.error_reply('ERR mode must be value or tombstone')
  end
  local stored = redis.call('HGET', keys[1], 'v')
  if stored and canonical(stored) and greater(stored, version) then return 0 end
  redis.call('DEL', keys[1])
  if mode == 'value' then
    redis.call('HSET', keys[1], 'v', version, 'd', args[4])
  else
    redis.call('HSET', keys[1], 'v', version)
  end
  redis.call('PEXPIRE', keys[1], ttl)
  return 1
end

redis.register_function('fill_if_lease', fill_if_lease)
redis.register_function('put_if_newer', put_if_newer)
