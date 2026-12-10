local t = require('luatest')
local bit = require('bit')
local ffi = require('ffi')
local fio = require('fio')

local ffi_io = require('luatest.ffi_io')

ffi.cdef([[
    int fcntl(int fildes, int cmd, ...);
]])

local F_GETFD = 1
local FD_CLOEXEC = 1

local function get_cloexec(fd)
    local flags = ffi.C.fcntl(fd, F_GETFD)
    t.assert(flags >= 0, 'fcntl call failed')
    return bit.band(flags, FD_CLOEXEC) ~= 0
end

local function fd_is_open_in_child(fd)
    local f = io.popen(string.format(
        'if [ -e /dev/fd/%d ]; then echo open; else echo closed; fi', fd))
    local result = f:read('*a'):gsub('%s+', '')
    f:close()
    return result == 'open'
end

local g = t.group('ffi_io')

g.test_create_pipe_sets_cloexec = function()
    local pipes = ffi_io.create_pipe()
    t.assert(get_cloexec(pipes[0]))
    t.assert(get_cloexec(pipes[1]))
end

g.test_set_cloexec = function()
    local pipes = ffi_io.create_pipe()
    ffi_io.set_cloexec(pipes[1], false)
    t.assert_not(get_cloexec(pipes[1]))
    ffi_io.set_cloexec(pipes[1], true)
    t.assert(get_cloexec(pipes[1]))
end

g.test_pipe_not_inherited_by_child = function()
    t.skip_if(not fio.path.exists('/dev/fd'), 'requires /dev/fd')
    local pipes = ffi_io.create_pipe()
    t.assert_not(fd_is_open_in_child(pipes[0]))
    t.assert_not(fd_is_open_in_child(pipes[1]))
end
