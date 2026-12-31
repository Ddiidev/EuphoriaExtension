namespace paths

include std/filesys.e
include std/search.e
include std/text.e
include std/dll.e
include std/machine.e

-- Euphoria 4.x uses the local code page for Windows file names.
ifdef WINDOWS then
    constant kernel = open_dll("kernel32.dll"),
        widen = define_c_func(kernel,"MultiByteToWideChar",
            {C_INT,C_INT,C_POINTER,C_INT,C_POINTER,C_INT}, C_INT),
        narrow = define_c_func(kernel,"WideCharToMultiByte",
            {C_INT,C_INT,C_POINTER,C_INT,C_POINTER,C_INT,C_POINTER,C_POINTER}, C_INT)

    function convert(sequence bytes, integer from_cp, integer to_cp)
        integer count = length(bytes)
        for i = 1 to count do
            if bytes[i] < 128 then continue end if
            atom src = allocate_string(bytes), wide = allocate(count*2), dest = allocate(count*4)
            integer n = c_func(widen,{from_cp,8,src,count,wide,count})
            integer written = c_func(narrow,{to_cp,0,wide,n,dest,4*count,0,0})
            if written > 0 then bytes = peek({dest,written}) end if
            free(src)
            free(wide)
            free(dest)
            exit
        end for
        return bytes
    end function
end ifdef

public function native(sequence name)
    ifdef WINDOWS then
        return convert(name,65001,0)
    elsedef
        return name
    end ifdef
end function

public function utf8(sequence name)
    ifdef WINDOWS then
        return convert(name,0,65001)
    elsedef
        return name
    end ifdef
end function

public function key(sequence path)
    ifdef WINDOWS then
        return lower(path)
    elsedef
        return path
    end ifdef
end function

public function join(sequence base, sequence name)
    name = find_replace('/',find_replace('\\',name,SLASH),SLASH)
    if absolute_path(name) then return canonical_path(name) end if
    return canonical_path(base & SLASH & name)
end function

public function within(sequence path, sequence folder)
    if not length(folder) then return 0 end if
    if folder[$] != SLASH then folder &= SLASH end if
    return begins(key(folder), key(path))
end function

constant hex = "0123456789ABCDEF"
public function from_uri(object uri)
    if atom(uri) then return "" end if
    if not begins("file:///",uri) then return "" end if
    sequence path = ""
    integer i = 8
    while i <= length(uri) do
        integer c = uri[i]
        if c = '%' then
            if i+2 > length(uri) then return "" end if
            integer hi = find(upper(uri[i+1]),hex), lo = find(upper(uri[i+2]),hex)
            if not hi or not lo then return "" end if
            c = (hi-1)*16+lo-1
            i += 2
        end if
        if not c then return "" end if
        path &= c
        i += 1
    end while
    ifdef WINDOWS then
        if length(path) < 4 or path[3] != ':' then return "" end if
        path = path[2..$]
    end ifdef
    return join("",native(path))
end function

public function uri(sequence path)
    path = find_replace('\\',utf8(path),'/')
    sequence result = "file://"
    ifdef WINDOWS then
        result &= '/'
        path[1] = upper(path[1])
    end ifdef
    for i = 1 to length(path) do
        integer c = path[i]
        if (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z')
            or (c >= '0' and c <= '9') or find(c,"-._~/:+") then
            result &= c
        else
            result &= {'%',hex[1+floor(c/16)],hex[1+remainder(c,16)]}
        end if
    end for
    return result
end function
