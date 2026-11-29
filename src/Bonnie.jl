module Bonnie

import Bonito
using Bonito: AbstractAsset, AbstractAssetServer, App, FrontendConnection, Session,
    WebSocketHandler, @js_str
using HTTP
using HTTP: WebSockets
using HTTP.WebSockets: WebSocket
using URIs: URI, escapeuri, unescapeuri
using Base.ScopedValues

export Embedding, TransportPolicy, PageHandle, PageUnavailable, MissingBonnieContext,
    bonnie_middleware, dispatch, current_embedding, current_request, current_page,
    with_bonnie, get_native_app, url_path_for, render_page, attach_page, page_id,
    app_page, app_html, app_page_html, head_content, default_app_page_template,
    iframe_for, setup!, on_cleanup!, own!, stats, sweep!,
    figure_page, figure_html, figure_page_html

include("consts.jl")
include("registry.jl")
include("assets.jl")
include("connection.jl")
include("context.jl")
include("router.jl")
include("middleware.jl")
include("html.jl")
include("pages.jl")
include("safe.jl")

"""
    figure_page(fig; kw...) / figure_html([page,] fig) / figure_page_html(fig; kw...)

WGLMakie conveniences for the corresponding app helpers. Load WGLMakie to
activate these methods. Create figures inside an `App` callback when they
need access to the session for resource ownership.
"""
function figure_page end
"""Render a WGLMakie figure as a fragment inside an explicit page scope."""
function figure_html end
"""Render a WGLMakie figure as an independent standalone HTML document."""
function figure_page_html end

"""
    setup!(Val(:oxygen); app = Oxygen, embedding = Embedding(), manage_routing = true)

Register an integration on an Oxygen app module (load Oxygen first). Returns
an owned handle with `embedding`, `middleware`, and `app` fields. Install
`handle.middleware` with Oxygen's `serve`; Oxygen's `terminate` closes the
embedding. `close(handle)` also closes it, without closing the host server.
Pass an existing embedding to transfer ownership to the integration. Remaining
keywords construct an embedding when none is supplied. A closed integration
must be replaced before restarting the server.
"""
function setup!(::Val{F}; kw...) where {F}
    error(
        F === :oxygen ? "Load Oxygen before calling setup!(Val(:oxygen))." :
            "Unknown framework: $(F). Available: :oxygen."
    )
end

end
