namespace rpc

include json.e
include transport.e

public procedure respond(object id, object result)
    transport:send(json:encode(json:obj({"jsonrpc","2.0","id",id,"result",result})))
end procedure

public procedure error(object id, integer code, sequence message)
    sequence err = json:obj({"code",code,"message",message})
    transport:send(json:encode(json:obj({"jsonrpc","2.0","id",id,"error",err})))
end procedure

public procedure notify(sequence method, object params)
    transport:send(json:encode(json:obj({"jsonrpc","2.0","method",method,"params",params})))
end procedure
