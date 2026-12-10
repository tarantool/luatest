local t = require('luatest')
local bit = require('bit')
local ffi = require('ffi')
local fio = require('fio')

ffi.cdef([[
    int fcntl(int fildes, int cmd, ...);
    int getpid(void);
]])

local F_GETFD = 1
local FD_CLOEXEC = 1

local function list_fds(pid)
    local dir = string.format('/proc/%d/fd', pid)
    local fds = {}
    local entries = fio.listdir(dir)
    if entries == nil then
        return fds
    end
    for _, name in ipairs(entries) do
        local fd = tonumber(name)
        if fd ~= nil then
            local target = fio.readlink(dir .. '/' .. name)
            if target ~= nil then
                fds[fd] = target
            end
        end
    end
    return fds
end

local g = t.group('log')

g.test_logger_pipe_cloexec = function()
    t.skip_if(not fio.path.exists('/proc/self/fd'), 'requires /proc')

    local tarantool_log = require('log')
    t.skip_if(type(tarantool_log.pid) ~= 'function',
              'requires log.pid()')

    local logger_pid = tarantool_log.pid()
    t.skip_if(logger_pid == nil or logger_pid <= 0 or
              not fio.path.exists(string.format('/proc/%d/fd', logger_pid)),
              'logger process is not running')

    local logger_stdin = fio.readlink(
        string.format('/proc/%d/fd/0', logger_pid))
    t.assert(logger_stdin ~= nil and logger_stdin:match('^pipe:%[') ~= nil,
             'missing logger stdin pipe')

    local fds = list_fds(ffi.C.getpid())
    local found = false
    for fd, target in pairs(fds) do
        if fd > 2 and target == logger_stdin then
            found = true
            local flags = ffi.C.fcntl(fd, F_GETFD)
            t.assert(flags >= 0, 'fcntl call failed')
            t.assert(bit.band(flags, FD_CLOEXEC) ~= 0,
                     string.format('logger pipe fd %d is inherited', fd))
        end
    end
    t.assert(found, 'logger pipe write end is not found')
end

g.test_logger_process_fds = function()
    t.skip_if(not fio.path.exists('/proc'), 'requires /proc')

    local tarantool_log = require('log')
    t.skip_if(type(tarantool_log.pid) ~= 'function',
              'requires log.pid()')

    local logger_pid = tarantool_log.pid()
    t.skip_if(logger_pid == nil or logger_pid <= 0 or
              not fio.path.exists(string.format('/proc/%d/fd', logger_pid)),
              'logger process is not running')

    local fds = list_fds(logger_pid)
    t.assert(fds[0] ~= nil and fds[0]:match('^pipe:%[') ~= nil,
             'missing logger stdin pipe')
    t.assert(fds[1] ~= nil and fds[1]:match('^pipe:%[') ~= nil,
             'missing logger stdout pipe')
    t.assert_not_equals(fds[0], fds[1])
    t.assert_equals(fds[2], '/dev/null')
end
