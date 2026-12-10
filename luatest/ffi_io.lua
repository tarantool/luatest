local errno = require('errno')
local ffi = require('ffi')
local socket = require('socket')

ffi.cdef([[
    int close(int fildes);
    int dup2(int oldfd, int newfd);
    int fcntl(int fildes, int cmd, ...);
    int fileno(struct FILE *stream);
    int pipe(int fildes[2]);

    ssize_t read(int fd, void *buf, size_t count);
]])

local F_SETFD = 2
local FD_CLOEXEC = 1

local export = {}

--- Set or clear the close-on-exec flag of a descriptor.
--
-- Descriptors without the flag are inherited by child processes. It is
-- dangerous for pipe descriptors: a long living child keeps both the read
-- and the write ends of the pipe open, so it never gets EOF or SIGPIPE and
-- the pipe is leaked.
function export.set_cloexec(fd, enabled)
    local flags = enabled and FD_CLOEXEC or 0
    -- The last argument is variadic, so cast it to int explicitly: LuaJIT
    -- passes plain Lua numbers as doubles in variadic calls.
    if ffi.C.fcntl(fd, F_SETFD, ffi.cast('int', flags)) < 0 then
        error('fcntl call failed: ' .. errno.strerror())
    end
end

function export.create_pipe()
    local fildes = ffi.new('int[?]', 2)
    if ffi.C.pipe(fildes) ~= 0 then
        error('pipe call failed: ' .. errno.strerror())
    end
    local ok, err = pcall(function()
        export.set_cloexec(fildes[0], true)
        export.set_cloexec(fildes[1], true)
    end)
    if not ok then
        ffi.C.close(fildes[0])
        ffi.C.close(fildes[1])
        error(err, 0)
    end
    ffi.gc(fildes, function(x)
        ffi.C.close(x[0])
        ffi.C.close(x[1])
    end)
    return fildes
end

export.READ_BUFFER_SIZE = 4096
export.READ_PIPE_TIMEOUT = 1

-- Read fd into chunks array while it's readable.
function export.read_fd(fd, chunks, options)
    local buffer_size = options and options.buffer_size or export.READ_BUFFER_SIZE
    local timeout = options and options.timeout or export.READ_TIMEOUT
    chunks = chunks or {}
    local buffer
    while socket.iowait(fd, 'R', timeout) ~= '' do
        timeout = 0 -- next iowait must return immediately
        buffer = buffer or ffi.new('char[?]', buffer_size)
        local count = ffi.C.read(fd, buffer, buffer_size)
        if count < 0 then
            error('read pipe failed: ' .. errno.strerror())
        end
        table.insert(chunks, ffi.string(buffer, count))
    end
    return chunks
end

-- Call `dup2` for io object to change it's descriptor.
function export.dup2_io(oldfd, newio)
    ffi.C.dup2(oldfd, ffi.C.fileno(newio))
end

return export
