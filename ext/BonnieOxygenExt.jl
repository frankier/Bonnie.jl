module BonnieOxygenExt

using Bonnie, Oxygen, HTTP

struct OxygenIntegration{M}
    embedding::Embedding
    middleware::M
    app::Module
end
Base.close(i::OxygenIntegration) = close(i.embedding)
Base.isopen(i::OxygenIntegration) = isopen(i.embedding)

# Only installation bookkeeping is global. Sessions/resources belong solely
# to each handle; weak references do not extend their lifetime.
const INSTALLATIONS = WeakKeyDict{Module, Dict{String, WeakRef}}()
const INSTALL_LOCK = ReentrantLock()

function Bonnie.setup!(
        ::Val{:oxygen}; app::Module = Oxygen,
        embedding::Union{Nothing, Embedding} = nothing,
        manage_routing::Bool = true, kw...
    )
    !isnothing(embedding) && !isempty(kw) && throw(ArgumentError("configure the supplied embedding directly"))
    e = isnothing(embedding) ? Embedding(; kw...) : embedding
    Bonnie.check_open(e)
    scope = handler -> req -> begin
        isopen(e) || return HTTP.Response(503)
        with_bonnie(() -> handler(req), e; request = req, native_app = app)
    end
    middleware = Oxygen.LifecycleMiddleware(; middleware = scope, on_shutdown = () -> close(e))
    handle = OxygenIntegration(e, middleware, app)
    manage_routing || return handle
    lock(INSTALL_LOCK) do
        mounts = get!(INSTALLATIONS, app) do
            Dict{String, WeakRef}()
        end
        previous = get(mounts, e.prefix, WeakRef(nothing)).value
        !isnothing(previous) && isopen(previous) &&
            throw(ArgumentError("a live Bonnie integration already owns $(e.prefix) on this Oxygen app"))
        # Stream routes use exactly the same upgrade code as raw HTTP, so
        # authorization, origin checks, and frame limits cannot diverge.
        handler = function (req::HTTP.Request)
            if HTTP.WebSockets.isupgrade(req) && !isnothing(Bonnie.websocket_id(e, req))
                stream = req.context[:stream]
                dispatch(e, stream; request = req)
                # Oxygen's outer HTTP.streamhandler still expects a response.
                # The upgrade/denial has already written to the stream; return
                # metadata with an EmptyBody so it never writes the body twice.
                return HTTP.Response(stream.response.status, copy(stream.response.headers); body = HTTP.EmptyBody())
            end
            return dispatch(e, req)
        end
        app.route(handler, ["GET", "HEAD", "POST", "PUT", "DELETE", "PATCH", "OPTIONS", "CONNECT", "TRACE"], e.prefix * "/**")
        mounts[e.prefix] = WeakRef(e)
    end
    return handle
end

end
