local checks = require('checks')
local fio = require('fio')
local tarantool_log = require('log')

local OutputBeautifier = require('luatest.output_beautifier')
local ffi_io = require('luatest.ffi_io')
local utils = require('luatest.utils')

-- Utils for logging
local log = {}
local default_level = 'info'
local is_initialized = false

-- Tarantool creates the logger pipe without FD_CLOEXEC, so children forked
-- by luatest inherit its write end and keep the logger process alive.
-- The descriptor is not exposed by the log module, so find pipe descriptors
-- created during log.cfg() through /proc on Linux and mark them
-- close-on-exec. On systems without procfs the descriptors are left as is.
local function get_pipe_fds()
    local dir = '/proc/self/fd'
    local entries = fio.listdir(dir)
    if entries == nil then
        return nil
    end
    local fds = {}
    for _, name in ipairs(entries) do
        local fd = tonumber(name)
        if fd ~= nil and fd > 2 and
           (fio.readlink(dir .. '/' .. name) or ''):match('^pipe:%[') then
            fds[fd] = true
        end
    end
    return fds
end

local function set_new_pipes_cloexec(old_fds)
    local new_fds = get_pipe_fds()
    if old_fds == nil or new_fds == nil then
        return
    end
    for fd in pairs(new_fds) do
        if not old_fds[fd] then
            ffi_io.set_cloexec(fd, true)
        end
    end
end

function log.initialize(options)
    checks({
        vardir = 'string',
        log_file = '?string',
        log_prefix = '?string',
    })
    if is_initialized then
        return
    end

    local vardir = options.vardir
    local luatest_log_prefix = options.log_prefix or 'luatest'
    local luatest_log_file = fio.pathjoin(vardir, luatest_log_prefix .. '.log')
    local unified_log_file = options.log_file

    if unified_log_file then
        -- Save the file descriptor as a global variable to use it in
        -- the `output_beautifier` module.
        local fh = fio.open(unified_log_file, {'O_CREAT', 'O_WRONLY', 'O_TRUNC'},
                            tonumber('640', 8))
        rawset(_G, 'log_file', {fh = fh})
    end

    local output_beautifier = OutputBeautifier:new({
        file = luatest_log_file,
        prefix = luatest_log_prefix,
    })
    output_beautifier:enable()

    -- Redirect all logs to the pipe created by OutputBeautifier.
    --
    -- Write through a pipe to enable non-blocking mode. Required to prevent
    -- a deadlock in case a test performs a lot of checks without yielding
    -- execution to the fiber processing logs (gh-416).
    local log_pipe_fd = output_beautifier.pipes.stdout[1]
    local log_cfg = string.format('| exec cat > /dev/fd/%d 2>/dev/null',
                                  log_pipe_fd)

    -- Logging cannot be initialized without configuring the `box` engine
    -- on a version less than 2.5.1 (see more details at [1]). Otherwise,
    -- this causes the `attempt to call field 'cfg' (a nil value)` error,
    -- so there are the following limitations:
    --     1. There is no `luatest.log` file (but logs are still available
    --        in stdout and in the `run.log` file);
    --     2. All logs from luatest are non-formatted and look like:
    --
    --        luatest | My log message
    --
    -- [1]: https://github.com/tarantool/tarantool/issues/689
    if utils.version_current_ge_than(2, 5, 1) then
        -- The write end of the beautifier pipe is referenced by the command
        -- above, so it must be inherited by the logger process. Restore the
        -- flag right after the logger is forked: the child has its own copy
        -- of the descriptor flags, so it keeps the descriptor, while later
        -- children spawned by luatest do not inherit it.
        local old_pipe_fds = get_pipe_fds()
        ffi_io.set_cloexec(log_pipe_fd, false)
        utils.reraise_and_ensure(function()
            -- Initialize logging for luatest runner.
            -- The log format will be as follows:
            --     YYYY-MM-DD HH:MM:SS.ZZZ [ID] main/.../luatest I> ...
            require('log').cfg{
                log = log_cfg,
                nonblock = true,
            }
        end, nil, function()
            ffi_io.set_cloexec(log_pipe_fd, true)
        end)
        set_new_pipes_cloexec(old_pipe_fds)
    end

    is_initialized = true
end

local function _log(level, msg, ...)
    if utils.version_current_ge_than(2, 5, 1) then
        return tarantool_log[level](msg, ...)
    end
end

--- Extra wrapper for `__call` function
-- An additional function that takes `table` as
-- the first argument to call table function.
local function _log_default(t, msg, ...)
    return t[default_level](msg, ...)
end

function log.info(msg, ...)
    return _log('info', msg, ...)
end

function log.warn(msg, ...)
    return _log('warn', msg, ...)
end

function log.error(msg, ...)
    return _log('error', msg, ...)
end

setmetatable(log, {__call = _log_default})

return log
