namespace channel

include std/dll.e as dll
include std/machine.e as mem
include std/serialize.e as wire

ifdef WINDOWS then
    constant kernel = dll:open_dll("kernel32.dll"),
        pointer = dll:C_POINTER, dword = dll:C_UINT,
        peek_pipe = dll:define_c_func(kernel, "PeekNamedPipe",
            {pointer, pointer, dword, pointer, pointer, pointer}, dll:C_INT),
        read_file = dll:define_c_func(kernel, "ReadFile",
            {pointer, pointer, dword, pointer, pointer}, dll:C_INT),
        write_file = dll:define_c_func(kernel, "WriteFile",
            {pointer, pointer, dword, pointer, pointer}, dll:C_INT)

    public function ready(atom handle)
        atom available = mem:allocate(4, 1)
        if not c_func(peek_pipe, {handle, 0, 0, 0, available, 0}) then
            return -1
        end if
        return peek4u(available)
    end function

    function transfer(atom handle, atom buffer, integer size, integer writing)
        atom transferred = mem:allocate(4, 1)
        integer operation = read_file
        if writing then operation = write_file end if
        if not c_func(operation, {handle, buffer, size, transferred, 0}) then return 0 end if
        return peek4u(transferred)
    end function
elsedef
    constant libc = dll:open_dll({"libc.so.6", "/usr/lib/libSystem.B.dylib", ""}),
        poll_fd = dll:define_c_func(libc, "poll", {dll:C_POINTER, dll:C_ULONG, dll:C_INT}, dll:C_INT),
        read_fd = dll:define_c_func(libc, "read", {dll:C_INT, dll:C_POINTER, dll:C_ULONG}, dll:C_LONG),
        write_fd = dll:define_c_func(libc, "write", {dll:C_INT, dll:C_POINTER, dll:C_ULONG}, dll:C_LONG)

    public function ready(atom handle)
        -- struct pollfd contains an int and two shorts on Linux and Darwin.
        atom fd = mem:allocate(8, 1)
        poke4(fd, handle)
        poke2(fd+4, {1, 0}) -- POLLIN
        integer status = c_func(poll_fd, {fd, 1, 0})
        if status <= 0 then return status end if
        if and_bits(peek2u(fd+6), 1) then return 1 end if
        return -1
    end function

    function transfer(atom handle, atom buffer, integer size, integer writing)
        integer operation = read_fd
        if writing then operation = write_fd end if
        return c_func(operation, {handle, buffer, size})
    end function
end ifdef

public function read(atom handle, integer size)
    atom buffer = mem:allocate(size, 1)
    integer count = transfer(handle, buffer, size, 0)
    if count <= 0 then return 0 end if
    return peek({buffer, count})
end function

function transfer_exact(atom handle, atom buffer, integer size, integer writing)
    integer offset = 0
    while offset < size do
        integer count = transfer(handle, buffer + offset, size - offset, writing)
        if count <= 0 then return 0 end if
        offset += count
    end while
    return 1
end function

public function send(atom handle, object message)
    sequence payload = wire:serialize(message)
    atom buffer = mem:allocate(4 + length(payload), 1)
    poke4(buffer, length(payload))
    poke(buffer + 4, payload)
    return transfer_exact(handle, buffer, 4 + length(payload), 1)
end function

-- Only the adapter and its debuggee write to these private pipes.
public function receive(atom handle)
    atom header = mem:allocate(4, 1)
    if not transfer_exact(handle, header, 4, 0) then return 0 end if
    atom size = peek4u(header)
    if not size or size > 32*1024*1024 then return 0 end if
    atom payload = mem:allocate(size, 1)
    if not transfer_exact(handle, payload, size, 0) then return 0 end if
    sequence decoded = wire:deserialize(peek({payload, size}))
    return decoded[1]
end function
