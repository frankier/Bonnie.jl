struct BonnieMiddleware{H, S}
    embedding::Embedding
    handler::H
    stream_handler::S
    manage_routing::Bool
end

"""
    bonnie_middleware(handler, embedding; manage_routing = true, stream_handler = nothing)
    bonnie_middleware(handler; embedding = Embedding(), kw...)

Scope the embedding and real request around a host handler. Serve with
`HTTP.listen!`. `manage_routing=false` delegates ALL routing, including
WebSocket handshakes; manually call `dispatch(embedding, stream)` where desired.
`stream_handler` delegates unhandled streams, including other host WebSockets;
by default HTTP's request-to-stream adapter calls `handler`.

The middleware borrows the embedding. Close the embedding after stopping
request admission, and before waiting for active host connections to drain.
The keyword form forwards remaining configuration to a new `Embedding`.
"""
function bonnie_middleware(handler, e::Embedding; manage_routing::Bool = true, stream_handler = nothing)
    return BonnieMiddleware(e, handler, stream_handler, manage_routing)
end
function bonnie_middleware(
        handler; embedding::Union{Nothing, Embedding} = nothing,
        manage_routing::Bool = true, stream_handler = nothing, kw...
    )
    !isnothing(embedding) && !isempty(kw) && throw(ArgumentError("configure the supplied embedding directly"))
    e = isnothing(embedding) ? Embedding(; kw...) : embedding
    return bonnie_middleware(handler, e; manage_routing, stream_handler)
end

function (m::BonnieMiddleware)(req::HTTP.Request)
    isopen(m.embedding) || return HTTP.Response(503)
    return with_bonnie(m.embedding; request = req) do
        if m.manage_routing
            response = dispatch(m.embedding, req)
            isnothing(response) || return response
        end
        m.handler(req)
    end
end

function (m::BonnieMiddleware)(stream::HTTP.Stream)
    if !isopen(m.embedding)
        HTTP.streamhandler(_ -> HTTP.Response(503))(stream)
    elseif !(m.manage_routing && dispatch(m.embedding, stream))
        with_bonnie(m.embedding; request = stream.message) do
            handler = isnothing(m.stream_handler) ? HTTP.streamhandler(m.handler) : m.stream_handler
            handler(stream)
        end
    end
    return
end
