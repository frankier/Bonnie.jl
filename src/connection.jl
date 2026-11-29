mutable struct EmbeddedConnection <: Bonito.AbstractWebsocketConnection
    embedding::Embedding
    handler::WebSocketHandler
    session::Union{Nothing, Session}
end
EmbeddedConnection(e::Embedding) = EmbeddedConnection(e, WebSocketHandler(), nothing)
Base.isopen(c::EmbeddedConnection) = isopen(c.handler)
Base.write(c::EmbeddedConnection, bytes::AbstractVector{UInt8}) = write(c.handler, bytes)
Bonito.websocket_handlers(c::EmbeddedConnection) = (c.handler,)

function Base.close(c::EmbeddedConnection)
    close(c.handler)
    session = c.session
    c.session = nothing
    if !isnothing(session)
        unregister!(c.embedding, session)
        Bonito.isclosed(session) || close(session)
    end
    return
end

function Bonito.setup_connection(session::Session{EmbeddedConnection})
    base = session.connection.embedding.prefix * "/ws"
    return js"""
        $(Bonito.Websocket).then(WS => {
            const proxy_url = window.location.protocol + "//" + window.location.host + $(base);
            WS.setup_connection({proxy_url, session_id: $(session.id),
                compression_enabled: $(session.compression_enabled), queries: [""]});
        })
    """
end

function claim_socket!(e::Embedding, session::Session, ws::WebSocket)
    c = session.connection::EmbeddedConnection
    return Bonito.lock_unwedged(c.handler; guard = session.deletion_lock) do
        valid = lock(e.lock) do
            !e.closed && get(e.roots, session.id, nothing) === session
        end
        (
            !valid || Bonito.isclosed(session) || session.closing ||
                expired(e, session)
        ) && return false
        Bonito.install_socket!(c.handler, ws)
        session.status == Bonito.SOFT_CLOSED && (session.status = Bonito.OPEN)
        return true
    end
end

function handle_websocket(e::Embedding, id::AbstractString, ws::WebSocket)
    session = lookup(e, id)
    (isnothing(session) || !claim_socket!(e, session, ws)) && return ws.close_transport!()
    handler = session.connection.handler
    try
        # Bonnie arbitrates registry admission; Bonito owns transport handover,
        # failed-write identity, and bounded sequential message processing.
        while Bonito.is_current_socket(handler, ws) && isopen(handler)
            bytes = Bonito.safe_read(ws)
            isnothing(bytes) && break
            Bonito.is_current_socket(handler, ws) || break
            try
                put!(session.inbox, bytes)
            catch err
                err isa InvalidStateException || rethrow()
                break
            end
        end
    finally
        ws.close_transport!()
        condition() = Bonito.is_current_socket(handler, ws) && !isopen(handler)
        if Bonito.allow_soft_close(e.cleanup_policy)
            Bonito.soft_close(session; condition)
        else
            Bonito.close_root_session(session; condition)
        end
    end
    return
end
