using Sockets

function wait_for(f; timeout = 10.0)
    deadline = time() + timeout
    while !f() && time() < deadline
        sleep(0.05)
    end
    return f()
end

slider_app() = App() do
    slider = Bonito.Slider(1:10)
    return Bonito.DOM.div(slider, Bonito.DOM.div(slider.value))
end

# The browser side of Bonito's protocol: plain msgpack, gzipped only if the
# session negotiated compression. (Bonito.serialize_binary is the *server*
# encoder and wraps payloads in msgpack extensions process_message rejects.)
function client_message(session, msg::AbstractDict)
    bytes = Bonito.MsgPack.pack(msg)
    session.compression_enabled && (bytes = Bonito.transcode(Bonito.GzipCompressor, bytes))
    return bytes
end

function free_port()
    server = Sockets.listen(Sockets.InetAddr(Sockets.ip"127.0.0.1", 0))
    _, port = Sockets.getsockname(server)
    close(server)
    return Int(port)
end

function initialize_page(ws, root)
    sessions = lock(root.deletion_lock) do
        [root; collect(values(root.children))]
    end
    for s in sessions
        WebSockets.send(
            ws, client_message(
                root, Dict{String, Any}(
                    "msg_type" => Bonito.JSDoneLoading, "exception" => "nothing", "session" => s.id
                )
            )
        )
    end
    @test wait_for(() -> all(s -> Bonito.isready(s; throw = false), sessions))
    return sessions
end

function with_http(f; handler = req -> app_page(slider_app()), kw...)
    e = Embedding(; asset_grace = 0, kw...)
    server = HTTP.listen!(bonnie_middleware(handler, e), "127.0.0.1", 0)
    return try
        f(e, "http://127.0.0.1:$(HTTP.port(server))")
    finally
        close(e)
        close(server)
    end
end


function upgrade_rejection(base, path; headers = Pair{String, String}[])
    return HTTP.get(
        base * path, [
            "Connection" => "Upgrade", "Upgrade" => "websocket",
            "Sec-WebSocket-Version" => "13", "Sec-WebSocket-Key" => "MDEyMzQ1Njc4OWFiY2RlZg==", headers...,
        ];
        status_exception = false
    ).status
end

function frame_policy_contract(e, base)
    HTTP.get(base * "/")
    root = only(values(e.roots))
    return WebSockets.open(replace(base, "http" => "ws") * "/bonito/ws/$(root.id)") do ws
        @test wait_for(() -> isopen(root))
        server_ws = @atomic root.connection.handler.socket
        @test server_ws.maxframesize == e.transport.maxframesize
        @test server_ws.maxfragmentation == e.transport.maxfragmentation
        WebSockets.send(ws, fill(UInt8('x'), e.transport.maxframesize + 1))
        error = try
            WebSockets.receive(ws); nothing
        catch err
            err
        end
        @test error isa WebSockets.WebSocketError
        @test error.message.code == 1009
    end
end

function receive_frame(ws; timeout = 15)
    timed_out = Ref(false)
    timer = Timer(timeout) do _
        timed_out[] = true
        ws.close_transport!()
    end
    try
        return WebSockets.receive(ws)
    finally
        close(timer)
        timed_out[] && error("timed out waiting for a WebSocket frame")
    end
end

function contract_app(control, last_value)
    return App() do session
        slider = Bonito.Slider(1:10)
        control[] = slider.value
        Bonito.on(v -> last_value[] = v, session, slider.value)
        Bonito.DOM.div(slider, Bonito.DOM.span(slider.value))
    end
end
