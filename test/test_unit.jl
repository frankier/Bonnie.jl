@testset "configuration, scope, URLs and methods" begin
    @test_throws MissingBonnieContext current_embedding()
    @test_throws ArgumentError current_page()
    @test current_request() === nothing
    e = Embedding(prefix = "/custom//bonito/", asset_grace = 0)
    try
        @test e.prefix == "/custom/bonito"
        for prefix in ("relative", "/", "/a/../b", "/a/%2f/b", "/a?b", "/a#b")
            @test_throws ArgumentError Embedding(; prefix)
        end
        for keyword in (:session_ttl, :reconnect_window, :fragment_ttl, :asset_grace, :sweep_interval)
            for value in (-1, Inf, NaN)
                @test_throws ArgumentError Embedding(; keyword => value)
            end
        end
        @test_throws ArgumentError Embedding(sweep_interval = 0)
        @test_throws ArgumentError TransportPolicy(maxframesize = 0)
        @test_throws ArgumentError TransportPolicy(maxfragmentation = -1)
        req = HTTP.Request("GET", "/actual?x=1", ["X-User" => "alice"])
        with_bonnie(e; request = req, native_app = :host) do
            @test current_embedding() === e
            @test current_request() === req
            @test get_native_app() === :host
            @test fetch(Threads.@spawn current_embedding()) === e
            @test url_path_for(:ws; session_id = "a/b ?") == "/custom/bonito/ws/a%2Fb%20%3F"
            @test url_path_for(:assets; key = "x.js") == "/custom/bonito/assets/x.js"
            @test_throws ArgumentError url_path_for(:ws)
            @test_throws ArgumentError url_path_for(:status; bogus = 1)
            @test_throws ArgumentError url_path_for(:missing)
            @test_throws ArgumentError app_html(slider_app())
        end
        @test_throws MissingBonnieContext current_embedding()
        @test get_native_app() === nothing
        @test dispatch(e, HTTP.Request("GET", "/custom/bonitofoo")) === nothing
        @test dispatch(e, HTTP.Request("GET", e.prefix)).status == 404
        @test dispatch(e, HTTP.Request("GET", e.prefix * "/status")).status == 404
        @test dispatch(e, HTTP.Request("POST", e.prefix * "/assets/x")).status == 405
        @test dispatch(e, HTTP.Request("GET", e.prefix * "/ws/x")).status == 426
    finally
        close(e)
    end
    @test stats(e) == (; open = false, sessions = 0, pending = 0, assets = 0, asset_leases = 0, timers = 0)
    close(e)
    @test_throws InvalidStateException app_page(slider_app(); embedding = e)
    @test_throws InvalidStateException with_bonnie(identity, e)
end

@testset "independent documents and explicit composition" begin
    e = Embedding(asset_grace = 0)
    other = Embedding(prefix = "/other", asset_grace = 0)
    try
        request = HTTP.Request("GET", "/actual?x=1", ["X-User" => "alice"])
        received = Ref{Any}(nothing)
        app = App(
            (session, req) -> begin
                received[] = req
                Bonito.DOM.div("real request")
            end
        )
        with_bonnie(e; request) do
            one = app_page_html(app; title = "T<itle")
            two = app_page_html(app)
            @test received[] === request
            @test occursin("<title>T&lt;itle</title>", one)
            @test count("Bonito.init_session", one) >= 2
            @test count("Bonito.init_session", two) >= 2
            @test stats(e).sessions == 2
        end
        saved = Ref{Any}(nothing)
        render_page(e; request) do page
            saved[] = page
            head = head_content(page)
            @test !isempty(head)
            @test isempty(head_content(page))
            first = app_html(page, slider_app())
            second = app_html(page, slider_app())
            @test count("Bonito.init_session", head * first * second) >= 3
            @test length(page.root.children) == 2
            @test fetch(
                Threads.@spawn try
                    app_html(page, slider_app())
                catch err
                    err isa ArgumentError
                end
            )
            with_bonnie(other) do
                @test_throws ArgumentError current_page()
                app_page(slider_app())
            end
            @test current_page() === page
            @test Bonnie.Safe.app_html(page, slider_app()) isa HTML
            return head * first * second
        end
        @test saved[].request === nothing
        @test_throws InvalidStateException app_html(saved[], slider_app())
        @test !isempty(page_id(saved[]))
        @test stats(other).sessions == 1
        @test iframe_for("/p?a=1&b=2"; height = 120) ==
            "<iframe src=\"/p?a=1&amp;b=2\" width=\"100%\" height=\"120\" frameborder=\"0\"></iframe>"
        @test Bonnie.Safe.iframe_for("/p") isa HTML
        response = app_page(slider_app(); embedding = e, status = 201, headers = ["X-Test" => "yes"])
        @test response.status == 201
        @test HTTP.header(response, "Content-Type") == "text/html; charset=utf-8"
        @test HTTP.header(response, "Cache-Control") == "no-store"
    finally
        close(e)
        close(other)
    end
end

@testset "render rollback and owned resources" begin
    e = Embedding(asset_grace = 0)
    cleaned = Ref(0)
    global_observable = Bonito.Observable(1)
    baseline = length(global_observable.listeners)
    timer = Ref{Any}(nothing)
    app = App() do session
        Bonito.on(session, global_observable) do _
            nothing
        end
        on_cleanup!(session) do
            cleaned[] += 1
        end
        timer[] = own!(session, Timer(_ -> nothing, 10; interval = 10))
        Bonito.DOM.div("resources")
    end
    try
        @test_throws ErrorException app_page_html(
            app; embedding = e,
            template = (; kw...) -> error("broken template")
        )
        sweep!(e)
        @test stats(e).sessions == 0
        @test stats(e).pending == 0
        @test stats(e).assets == 0
        @test stats(e).timers == 0
        @test cleaned[] == 1
        @test !isopen(timer[])
        @test length(global_observable.listeners) == baseline
        @test_throws ErrorException app_page_html(App(() -> error("broken app")); embedding = e)
        @test stats(e).sessions == 0
        scope = Ref{Any}(nothing)
        @test_throws ArgumentError render_page(e) do page
            scope[] = page
            "forgot bootstrap"
        end
        @test Bonito.isclosed(scope[].root)
        late = own!(scope[].root, Timer(_ -> nothing, 10))
        @test !isopen(late)
        @test_throws ErrorException render_page(e) do page
            app_html(page, app)
            close(e)
            error("closed during render")
        end
        @test cleaned[] == 2
        @test stats(e).assets == 0
        @test_throws InvalidStateException app_page_html(app; embedding = e)
    finally
        close(e)
    end
end

@testset "asset leases, grace, and in-flight responses" begin
    e = Embedding(asset_grace = 0.05)
    a = Bonnie.EmbeddedAssetServer(e)
    b = similar(a)
    asset = Bonito.BinaryAsset(UInt8[1, 2, 3], "application/octet-stream")
    try
        url = Bonito.url(a, asset)
        @test Bonito.url(a, asset) == url
        @test Bonito.url(b, asset) == url
        @test stats(e).asset_leases == 2
        response = dispatch(e, HTTP.Request("GET", url))
        @test response.body == UInt8[1, 2, 3]
        head = dispatch(e, HTTP.Request("HEAD", url))
        @test isempty(head.body)
        @test HTTP.header(head, "Content-Length") == "3"
        ranged = dispatch(e, HTTP.Request("GET", url, ["Range" => "bytes=1-2"]))
        @test ranged.status == 206
        @test ranged.body == UInt8[2, 3]
        close(a)
        close(a)
        @test stats(e).asset_leases == 1
        @test dispatch(e, HTTP.Request("GET", url)).status == 200
        close(b)
        @test stats(e).asset_leases == 0
        @test dispatch(e, HTTP.Request("GET", url)).status == 200
        @test wait_for(() -> (sweep!(e); stats(e).assets == 0))
        @test dispatch(e, HTTP.Request("GET", url)).status == 404
        @test response.body == UInt8[1, 2, 3]
        @test_throws InvalidStateException Bonito.url(a, asset)
        @test stats(e).timers == 0
    finally
        close(e)
    end
end

@testset "attachment authorization, rollback, and pending deadlines" begin
    e = Embedding(
        fragment_ttl = 0.02, asset_grace = 0,
        authorize = (req, id) -> req !== nothing && HTTP.header(req, "X-User", "") == "alice"
    )
    req = HTTP.Request("GET", "/fragment", ["X-User" => "alice"])
    page = Ref{Any}(nothing)
    try
        render_page(e) do p
            page[] = p
            head_content(p)
        end
        root = page[].root
        id = page_id(page[])
        @test_throws PageUnavailable attach_page(identity, e, id)
        @test_throws PageUnavailable attach_page(identity, e, "missing"; request = req)
        @test_throws ErrorException attach_page(e, id; request = req) do p
            app_html(p, slider_app())
            error("partial response failed")
        end
        @test !Bonito.isclosed(root)
        @test isempty(root.children)
        @test stats(e).pending == 0
        attach_page(e, id; request = req) do p
            @test isempty(head_content(p))
            @test !isempty(app_html(p, slider_app()))
        end
        # A connected root must not hide an abandoned, never-mounted child.
        root.status = Bonito.OPEN
        @test stats(e).pending == 1
        @test wait_for(() -> (sweep!(e); isempty(root.children)))
        @test stats(e).sessions == 1
        @test stats(e).pending == 0
        attach_page(e, id; request = req) do p
            app_html(p, slider_app())
            sub = only(values(root.children))
            put!(sub.connection_ready, true)
        end
        sweep!(e)
        @test stats(e).pending == 0
        @test length(root.children) == 1
        close(root)
        @test_throws PageUnavailable attach_page(identity, e, id; request = req)
    finally
        close(e)
    end
end

@testset "TTL, sweeper ownership, and close during admission" begin
    e = Embedding(session_ttl = 0, sweep_interval = 0.01, asset_grace = 0)
    try
        app_page(slider_app(); embedding = e)
        @test wait_for(() -> stats(e).sessions == 0)
        @test wait_for(() -> stats(e).timers == 0)
    finally
        close(e)
    end
    e = Embedding(asset_grace = 0)
    @sync for _ in 1:8
        Threads.@spawn for _ in 1:20
            try
                app_page(slider_app(); embedding = e)
            catch err
                err isa Union{InvalidStateException, PageUnavailable} || rethrow()
            end
        end
        Threads.@spawn close(e)
    end
    @test stats(e).sessions == 0
    @test stats(e).assets == 0
    @test stats(e).timers == 0
end

@testset "setup fallback" begin
    @test_throws ErrorException setup!(Val(:unknown))
end

@testset "module URLs retain their original immutable bundle" begin
    e = Embedding(asset_grace = 0)
    server = Bonnie.EmbeddedAssetServer(e)
    module_asset = Bonito.Asset(
        nothing, true, :js, "", "bundle.js", "bundle.js",
        UInt8[1, 2], Ref("first"), ReentrantLock()
    )
    try
        first = Bonito.url(server, module_asset)
        module_asset.bundle_data[:] = UInt8[3, 4]
        module_asset.content_hash[] = "second"
        second = Bonito.url(server, module_asset)
        @test first != second
        @test dispatch(e, HTTP.Request("GET", first)).body == UInt8[1, 2]
        @test dispatch(e, HTTP.Request("GET", second)).body == UInt8[3, 4]
        @test occursin("immutable", HTTP.header(dispatch(e, HTTP.Request("GET", first)), "Cache-Control"))
    finally
        close(server)
        close(e)
    end
end
