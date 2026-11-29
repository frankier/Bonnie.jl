# Real module serving, handshake, updates on the wire, and resource release.
if !@isdefined(wait_for)
    using Test, Bonito, Bonnie, HTTP
    using HTTP.WebSockets
    include("helpers.jl")
end
import WGLMakie
using WGLMakie: Makie

@testset "WGLMakie serving, handshake, and disposal" begin
    @test Base.get_extension(Bonnie, :BonnieMakieExt) !== nothing
    WGLMakie.activate!()
    ys = Ref{Any}(nothing)
    closed = Ref(false)
    handler = function (req)
        app_page(
            App() do session
                ys[] = Bonito.Observable(collect(1.0:4.0))
                on_cleanup!(() -> closed[] = true, session)
                Makie.lines(ys[])
            end
        )
    end
    with_http(; handler, reconnect_window = 0) do e, base
        @info "WGLMakie: rendering"
        response = HTTP.get(base * "/"; request_timeout = 120)
        @test response.status == 200
        @info "WGLMakie: rendered"
        root = only(values(e.roots))
        asset_keys = lock(e.lock) do
            filter(k -> occursin(r"wglmakie"i, k), collect(keys(e.assets)))
        end
        @test !isempty(asset_keys)
        for key in asset_keys
            asset = HTTP.get(base * url_path_for(e, :assets; key))
            @test length(asset.body) > 10_000
        end
        WebSockets.open(replace(base, "http" => "ws") * "/bonito/ws/$(root.id)") do ws
            initialize_page(ws, root)
            @info "WGLMakie: initialized"
            ys[][] = collect(4.0:-1.0:1.0)
            # Scene subscriptions require browser JS. Their rendered updates
            # are exercised by the browser suite; verify the root wire here.
            Bonito.evaljs(root, Bonito.js"console.log('figure transport')")
            bytes = receive_frame(ws)
            @test bytes isa Vector{UInt8}
            @test Bonito.deserialize_binary(bytes, root.compression_enabled) isa Bonito.MsgPack.Extension
        end
        @test wait_for(() -> closed[])
        @test wait_for(() -> stats(e).sessions == 0)
        sweep!(e)
        @test stats(e).asset_leases == 0
        @test stats(e).assets == 0
        @test stats(e).timers == 0
    end
end
