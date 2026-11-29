# Run the same protocol/transport assertions against raw HTTP and Oxygen.
function adapter_contract(e, base; control = nothing, last_value = nothing)
    response = HTTP.get(base * "/")
    @test response.status == 200
    @test HTTP.header(response, "Cache-Control") == "no-store"
    root = only(values(e.roots))
    assets = unique(m.match for m in eachmatch(r"/bonito/assets/[A-Za-z0-9._%-]+", String(response.body)))
    @test !isempty(assets)
    for url in assets
        @test HTTP.get(base * url).status == 200
        @test isempty(HTTP.head(base * url).body)
    end
    @test HTTP.post(base * "/bonito/assets/x"; status_exception = false).status == 405
    @test upgrade_rejection(base, "/bonito/ws/missing") == 410
    ws_url = replace(base, "http" => "ws") * "/bonito/ws/$(root.id)"
    WebSockets.open(ws_url) do ws
        initialize_page(ws, root)
        @test isopen(root)
        if !isnothing(control)
            id = only(
                id for (id, entry) in root.session_objects if
                    (entry isa Bonito.CachedEntry ? entry.object : entry) === control[]
            )
            WebSockets.send(
                ws, client_message(
                    root, Dict{String, Any}(
                        "msg_type" => Bonito.UpdateObservable, "id" => id, "payload" => 7
                    )
                )
            )
            @test wait_for(() -> last_value[] == 7)
        end
        Bonito.evaljs(root, Bonito.js"console.log('wire assertion')")
        bytes = receive_frame(ws)
        @test bytes isa Vector{UInt8}
        @test Bonito.deserialize_binary(bytes, root.compression_enabled) isa Bonito.MsgPack.Extension
        @test ws.maxframesize > 0
    end
    @test wait_for(() -> stats(e).sessions == 0)
    sweep!(e)
    return @test stats(e).assets == 0
end

@testset "HTTP adapter contract" begin
    control, last_value = Ref{Any}(nothing), Ref(0)
    with_http(; handler = req -> app_page(contract_app(control, last_value)), reconnect_window = 0) do e, base
        adapter_contract(e, base; control, last_value)
    end
end

@testset "authorization before handshake and origin policy" begin
    authorize = (req, id) -> HTTP.header(req, "X-User", "") == "alice"
    with_http(; authorize) do e, base
        HTTP.get(base * "/")
        root = only(values(e.roots))
        url = replace(base, "http" => "ws") * "/bonito/ws/$(root.id)"
        @test upgrade_rejection(base, "/bonito/ws/$(root.id)") == 403
        @test upgrade_rejection(
            base, "/bonito/ws/$(root.id)";
            headers = ["X-User" => "alice", "Origin" => "https://other.invalid"]
        ) == 403
        WebSockets.open(url; headers = ["X-User" => "alice", "Origin" => base]) do ws
            initialize_page(ws, root)
        end
    end
end

@testset "reconnect, stale loops, failed transports, and expiry" begin
    with_http(; reconnect_window = 0.15, sweep_interval = 0.02) do e, base
        HTTP.get(base * "/")
        root = only(values(e.roots))
        url = replace(base, "http" => "ws") * "/bonito/ws/$(root.id)"
        WebSockets.open(url) do ws
            initialize_page(ws, root)
            # A reconnect replaces and closes the old transport. Its stale
            # finally must not soft-close the new owner.
            WebSockets.open(url) do newer
                @test wait_for(() -> isopen(root) && !Bonito.isclosed(root))
                Bonito.evaljs(root, Bonito.js"console.log('new owner')")
                @test !isempty(receive_frame(newer))
                @test root.status != Bonito.SOFT_CLOSED
            end
        end
        @test wait_for(() -> root.status == Bonito.SOFT_CLOSED)
        WebSockets.open(url) do ws
            @test wait_for(() -> isopen(root))
            # Simulate the same forced transport end used for failed writes.
            server_ws = @atomic root.connection.handler.socket
            server_ws.close_transport!()
        end
        @test wait_for(() -> root.status == Bonito.SOFT_CLOSED)
        @test wait_for(() -> stats(e).sessions == 0)
        @test Bonito.isclosed(root)
        @test upgrade_rejection(base, "/bonito/ws/$(root.id)") == 410
    end
end

@testset "manual routing delegates upgrades and unrelated host sockets" begin
    e = Embedding(asset_grace = 0)
    hits = Ref(0)
    host_stream = function (stream)
        hits[] += 1
        req = stream.message
        if Bonnie.target_path(req.target) == "/host-ws"
            WebSockets.upgrade(ws -> WebSockets.send(ws, "host"), stream)
        elseif HTTP.header(req, "X-Allow", "") == "yes"
            dispatch(e, stream)
        else
            HTTP.streamhandler(_ -> HTTP.Response(403))(stream)
        end
    end
    mw = bonnie_middleware(req -> app_page(slider_app()), e; manage_routing = false, stream_handler = host_stream)
    server = HTTP.listen!(mw, "127.0.0.1", 0)
    base = "http://127.0.0.1:$(HTTP.port(server))"
    try
        mw(HTTP.Request("GET", "/"))
        root = only(values(e.roots))
        url = replace(base, "http" => "ws") * "/bonito/ws/$(root.id)"
        @test upgrade_rejection(base, "/bonito/ws/$(root.id)") == 403
        WebSockets.open(url; headers = ["X-Allow" => "yes"]) do ws
            initialize_page(ws, root)
        end
        WebSockets.open(replace(base, "http" => "ws") * "/host-ws") do ws
            @test WebSockets.receive(ws) == "host"
        end
        @test hits[] == 3
    finally
        close(e)
        close(server)
    end
end

@testset "shutdown closes connected transports and rejects new work" begin
    with_http() do e, base
        HTTP.get(base * "/")
        root = only(values(e.roots))
        WebSockets.open(replace(base, "http" => "ws") * "/bonito/ws/$(root.id)") do ws
            initialize_page(ws, root)
            close(e)
            @test Bonito.isclosed(root)
            @test stats(e).sessions == 0
            @test HTTP.get(base * "/"; status_exception = false).status == 503
            @test_throws WebSockets.WebSocketError WebSockets.receive(ws)
        end
    end
end

@testset "HTTP configured frame limits" begin
    with_http(frame_policy_contract; transport = TransportPolicy(maxframesize = 64, maxfragmentation = 8))
end

@testset "sweep and socket admission are serialized" begin
    with_http(; session_ttl = 0.02, sweep_interval = 60) do e, base
        # Hold the session lock to force expiry and socket admission to contend.
        HTTP.get(base * "/")
        root = only(values(e.roots))
        root.closing_time = time() - 1
        @sync begin
            Threads.@spawn sweep!(e)
            Threads.@spawn begin
                @test upgrade_rejection(base, "/bonito/ws/$(root.id)") == 410
            end
        end
        @test Bonito.isclosed(root)
        @test stats(e).sessions == 0
    end
end
