import Oxygen

@testset "Oxygen adapter contract and lifecycle" begin
    handle = Bonnie.setup!(Val(:oxygen); reconnect_window = 0, asset_grace = 0)
    e = handle.embedding
    native = Ref{Any}(nothing)
    control, last_value = Ref{Any}(nothing), Ref(0)
    Oxygen.get("/") do req::HTTP.Request
        native[] = get_native_app()
        app_page(contract_app(control, last_value))
    end
    server = Oxygen.serve(;
        port = free_port(), middleware = [handle.middleware],
        async = true, show_banner = false, docs = false, metrics = false, access_log = nothing
    )
    try
        adapter_contract(e, "http://127.0.0.1:$(HTTP.port(server))"; control, last_value)
        @test native[] === Oxygen
        @test_throws ArgumentError Bonnie.setup!(Val(:oxygen))
    finally
        Oxygen.terminate()
    end
    @test !isopen(handle)
    @test stats(e).assets == 0
    close(handle)
    # A restart has fresh ownership instead of reopening a closed registry.
    replacement = Bonnie.setup!(Val(:oxygen); asset_grace = 0)
    @test replacement.embedding !== e
    close(replacement)
end

@testset "Oxygen uses the common authorization and transport policy" begin
    e = Embedding(
        transport = TransportPolicy(check_origin = req -> false, maxframesize = 32),
        authorize = (req, id) -> HTTP.header(req, "X-User", "") == "alice"
    )
    handle = setup!(Val(:oxygen); embedding = e)
    server = Oxygen.serve(;
        port = free_port(), middleware = [handle.middleware],
        async = true, show_banner = false, docs = false, metrics = false, access_log = nothing
    )
    try
        base = "http://127.0.0.1:$(HTTP.port(server))"
        HTTP.get(base * "/")
        root = only(values(e.roots))
        url = replace(base, "http" => "ws") * "/bonito/ws/$(root.id)"
        for headers in (Pair{String, String}[], ["X-User" => "alice", "Origin" => "https://example.invalid"])
            @test upgrade_rejection(base, "/bonito/ws/$(root.id)"; headers) == 403
        end
    finally
        Oxygen.terminate()
    end
    @test !isopen(e)
end

@testset "Oxygen configured frame limits" begin
    handle = setup!(Val(:oxygen); transport = TransportPolicy(maxframesize = 64, maxfragmentation = 8))
    server = Oxygen.serve(;
        port = free_port(), middleware = [handle.middleware],
        async = true, show_banner = false, docs = false, metrics = false, access_log = nothing
    )
    try
        frame_policy_contract(handle.embedding, "http://127.0.0.1:$(HTTP.port(server))")
    finally
        Oxygen.terminate()
    end
end
