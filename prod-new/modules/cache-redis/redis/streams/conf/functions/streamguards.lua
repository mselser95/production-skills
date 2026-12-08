#!lua name=streamguards
-- streamguards: ONE atomic compare for the work queue's consumer sweep, nothing else.
-- Loaded by an operator as `admin` (provisioning, like XGROUP CREATE): `FUNCTION LOAD REPLACE`; the library is persisted in the AOF
-- and survives a restart (proven by scripts/cache-streams-live.sh --durability). The `janitor` user may only CALL it
-- (ACL `+fcall|sweep_consumer`), never load, list, delete or replace a library, never EVAL. Every redis.call below is
-- checked against the CALLER's ACL: the janitor needs `+xinfo|consumers` and `+xgroup|delconsumer` and nothing more.
-- A missing library fails the sweep with an error (it never deletes anything by another path).
-- VERSION: the library reports its own version through `streamguards_version` (no keys, a number). The client
-- (streamq.LIB_VERSION) compares it before a sweep and loads this file again (FUNCTION LOAD REPLACE: one atomic
-- swap, a failed load leaves the old library in place) when it is absent or different. Raise LIB_VERSION here AND
-- in streamq.py on every change of this file (scripts/cache-check.sh fails if the two differ).
local LIB_VERSION = 2

local function streamguards_version(keys, args)
  return LIB_VERSION
end

-- sweep_consumer KEYS[stream] ARGV[group, consumer, min_idle_ms]
-- Deletes the consumer ONLY IF it holds zero pending entries and has been idle for at least min_idle_ms, in ONE
-- atomic step (no delivery can land between the check and the delete: the server runs a function to completion).
-- Returns 'deleted', 'pending' (kept: it holds pending entries), 'idle' (kept: it was active a moment ago) or
-- 'absent' (no such consumer). DELCONSUMER discards the consumer's pending records for good, hence the guard.
local function sweep_consumer(keys, args)
  local min_idle = tonumber(args[3])
  if #keys ~= 1 or #args ~= 3 or min_idle == nil or min_idle < 1 then
    return redis.error_reply('ERR sweep_consumer: KEYS[stream] ARGV[group, consumer, min_idle_ms >= 1]')
  end
  local rows = redis.call('XINFO', 'CONSUMERS', keys[1], args[1])
  for _, row in ipairs(rows) do
    local r = {}
    for i = 1, #row, 2 do r[row[i]] = row[i + 1] end
    if r.name == args[2] then
      if r.pending > 0 then return 'pending' end
      if r.idle < min_idle then return 'idle' end
      redis.call('XGROUP', 'DELCONSUMER', keys[1], args[1], args[2])
      return 'deleted'
    end
  end
  return 'absent'
end

redis.register_function('sweep_consumer', sweep_consumer)
redis.register_function('streamguards_version', streamguards_version)
