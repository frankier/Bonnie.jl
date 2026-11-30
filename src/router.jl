"""
    url_path_for([embedding,] name; params...) -> String

Generate a URL for `:ws` (`session_id`), `:assets` (`key`), or `:status`.
Values are escaped as single path segments; missing/extra parameters fail.
"""
function url_path_for(e::Embedding, name::Symbol; params...)
    route, parameter = name === :ws ? ("ws", :session_id) :
        name === :assets ? ("assets", :key) :
        name === :status ? ("status", nothing) :
        throw(ArgumentError("unknown route: $name"))
    expected = isnothing(parameter) ? () : (parameter,)
    Tuple(keys(params)) == expected || throw(ArgumentError("$name requires parameters $expected"))
    return e.prefix * "/" * route * (isnothing(parameter) ? "" : "/" * segment(params[parameter]))
end
url_path_for(name::Symbol; kw...) = url_path_for(current_embedding(), name; kw...)

function prefix_relative(e::Embedding, path::AbstractString)
    path == e.prefix && return ""
    startswith(path, e.prefix * "/") || return nothing
    return path[nextind(path, lastindex(e.prefix)):end]
end

function route_parts(e::Embedding, req::HTTP.Request)
    rel = prefix_relative(e, target_path(req.target))
    isnothing(rel) && return nothing
    return split(rel, '/'; keepempty = false)
end

function websocket_id(e::Embedding, req::HTTP.Request)
    parts = route_parts(e, req)
    (isnothing(parts) || length(parts) != 2 || parts[1] != "ws") && return nothing
    id = unescapeuri(parts[2])
    (isempty(id) || occursin('/', id)) && return nothing
    return id
end

function authorized_root(e::Embedding, req, id::AbstractString)
    isopen(e) || throw(PageUnavailable(503, String(id)))
    e.authorize(req, id) === true || throw(PageUnavailable(403, String(id)))
    root = lookup(e, id)
    isnothing(root) && throw(PageUnavailable(410, String(id)))
    return root
end

function status_response(e::Embedding, req::HTTP.Request)
    isnothing(e.status_page_auth) && return HTTP.Response(404)
    e.status_page_auth(req) === true || return HTTP.Response(403)
    s = stats(e)
    return HTTP.Response(
        200, ["Content-Type" => "text/plain; charset=utf-8"];
        body = "sessions: $(s.sessions)\nassets: $(s.assets)\nuptime_seconds: $(round(time() - e.created; digits = 1))\nprefix: $(e.prefix)\n"
    )
end

function without_body(response::HTTP.Response)
    headers = copy(response.headers)
    HTTP.header(response, "Content-Length", "") == "" &&
        push!(headers, "Content-Length" => string(length(response.body)))
    return HTTP.Response(response.status, headers)
end

"""
    dispatch(embedding, request) -> Union{HTTP.Response, Nothing}
    dispatch(embedding, stream) -> Bool

Serve Bonnie routes or decline a request outside its mount. The stream method
performs WebSocket upgrades with the embedding's authorization and transport
policy, returning whether it handled the stream. It is the manual-routing
entry point for host authentication/instrumentation and stream composition.
Request-only WebSocket calls return 426; serve those routes at stream level.
Assets/status support GET and HEAD, WebSockets GET. Other methods return 405.
"""
function dispatch(e::Embedding, req::HTTP.Request)
    parts = route_parts(e, req)
    isnothing(parts) && return nothing
    isopen(e) || return HTTP.Response(503)
    ws = length(parts) == 2 && parts[1] == "ws"
    req.method in (ws ? ("GET",) : ("GET", "HEAD")) ||
        return HTTP.Response(405, ["Allow" => ws ? "GET" : "GET, HEAD"])
    response = if length(parts) == 2 && parts[1] == "assets"
        serve_asset_response(e, req, unescapeuri(parts[2]))
    elseif ws
        HTTP.Response(426, ["Upgrade" => "websocket"]; body = "Use Bonnie's stream handler for WebSockets")
    elseif parts == ["status"]
        status_response(e, req)
    else
        HTTP.Response(404)
    end
    return req.method == "HEAD" ? without_body(response) : response
end

function upgrade_response(e::Embedding, req::HTTP.Request, id::AbstractString)
    req.method == "GET" || return HTTP.Response(405, ["Allow" => "GET"])
    try
        root = authorized_root(e, req, id)
        valid = Bonito.lock_unwedged(root.connection.handler; guard = root.deletion_lock) do
            !Bonito.isclosed(root) && !root.closing && !expired(e, root)
        end
        valid || return HTTP.Response(410)
    catch err
        err isa PageUnavailable || rethrow()
        return HTTP.Response(err.status)
    end
    return nothing
end

function dispatch(e::Embedding, stream::HTTP.Stream; request::HTTP.Request = stream.message)
    req = request
    isnothing(route_parts(e, req)) && return false
    id = websocket_id(e, req)
    if !isnothing(id) && WebSockets.isupgrade(req)
        response = upgrade_response(e, req, id)
        if isnothing(response)
            t = e.transport
            checker = isnothing(t.check_origin) ? nothing : req -> t.check_origin(req)
            WebSockets.upgrade(
                stream; check_origin = checker,
                maxframesize = t.maxframesize, maxfragmentation = t.maxfragmentation
            ) do ws
                handle_websocket(e, id, ws)
            end
        else
            HTTP.streamhandler(_ -> response)(stream)
        end
    else
        HTTP.streamhandler(req -> dispatch(e, req))(stream)
    end
    return true
end
