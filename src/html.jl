render_dom(dom) = sprint(io -> show(io, MIME"text/html"(), dom))

function bonnie_session(e::Embedding; title = "Bonnie App")
    check_open(e)
    c = EmbeddedConnection(e)
    root = Session(c; asset_server = EmbeddedAssetServer(e), title)
    c.session = root
    try
        lock(e.lock) do
            e.closed && throw(InvalidStateException("embedding is closed", :closed))
            e.roots[root.id] = root
            e.leases[root.id] = 1
            ensure_sweeper!(e)
        end
    catch
        close(root)
        rethrow()
    end
    return root
end

function render_session(session::Session, app::App, request)
    # Bonito turns rendering errors into error DOM. Treat them as transaction
    # failures here so their sessions/resources cannot survive a failed response.
    dom = Bonito.session_dom(session, app; request = something(request, HTTP.Request()))
    isnothing(session.init_error[]) || throw(session.init_error[])
    html = render_dom(dom)
    Bonito.isclosed(session) && throw(PageUnavailable(410, session.id))
    Bonito.mark_displayed!(session)
    return html
end

function render_scope(f, page::PageHandle)
    e, root = page.embedding, page.root
    try
        result = with(
            f, CURRENT_PAGE => page, CURRENT_EMBEDDING => e,
            CURRENT_REQUEST => page.request
        )
        check_page(page)
        # A template that omits the root bootstrap cannot connect. Fail here
        # instead of retaining an unconnectable page until its TTL expires.
        page.emitted || throw(ArgumentError("render the page bootstrap with head_content or app_html"))
        # Deadlines start at handoff, not while later fragments are still
        # rendering. A slow template must not consume the browser's budget.
        if !page.attached && root.status == Bonito.DISPLAYED
            Bonito.mark_displayed!(root)
        end
        lock(e.lock) do
            e.closed && throw(InvalidStateException("embedding is closed", :closed))
            for sub in page.fragments
                Bonito.isclosed(sub) || (e.pending[sub.id] = (sub, time() + e.fragment_ttl))
            end
        end
        return result
    catch
        foreach(close_logged, page.fragments)
        lock(e.lock) do
            foreach(s -> delete!(e.pending, s.id), page.fragments)
        end
        page.attached || close_logged(root)
        rethrow()
    finally
        page.active = false
        page.request = nothing
        empty!(page.fragments)
        lock(e.lock) do
            n = get(e.leases, root.id, 0)
            n <= 1 ? delete!(e.leases, root.id) : (e.leases[root.id] = n - 1)
        end
    end
end

"""
    render_page(callback, embedding = current_embedding(); request = current_request())

Create an independent browser page and call `callback(page)`. All `app_html`
fragments in this scope share one root/transport. Include `head_content(page)`
once in a template, or let the first fragment emit it inline. The callback's
result is returned. Exceptions roll back the whole page, including resources
and asset leases. Every call creates a new page, even in the same request.
"""
function render_page(f, e::Embedding = current_embedding(); request = current_request())
    root = bonnie_session(e)
    page = PageHandle(e, root, request, nothing, false, true, false, Session[], current_task())
    return render_scope(() -> f(page), page)
end

"""
    attach_page(callback, embedding, id; request = current_request())

Authorize a later request and render new fragments on an existing page's root
connection. Returns `callback(page)`. Throws `PageUnavailable` on a missing,
expired, closed, or unauthorized target; never creates a replacement root.
On failure only fragments created by this call are closed. Fragments that
never initialize expire after `fragment_ttl`. Include the page ID in a header
or form value using the host framework; Bonnie does not prescribe a client.
"""
function attach_page(f, e::Embedding, id::AbstractString; request = current_request())
    root = authorized_root(e, request, id)
    Bonito.lock_unwedged(root.connection.handler; guard = root.deletion_lock) do
        lock(e.lock) do
            (
                e.closed || get(e.roots, id, nothing) !== root || Bonito.isclosed(root) ||
                    expired(e, root)
            ) && throw(PageUnavailable(410, String(id)))
            e.leases[root.id] = get(e.leases, root.id, 0) + 1
        end
    end
    page = PageHandle(e, root, request, nothing, true, true, true, Session[], current_task())
    return render_scope(() -> f(page), page)
end

"""
    head_content(page = current_page()) -> String

Emit the root bootstrap once per page render scope. Safe to call after body
fragments have already been rendered (returns empty then). Attached fragments
reuse their existing root and emit no bootstrap. Put this markup in the body
or before fragment scripts; it includes structural DOM, not just head tags.
"""
function head_content(page::PageHandle = current_page())
    check_page(page)
    page.emitted && return ""
    if isnothing(page.bootstrap)
        page.bootstrap = render_session(page.root, App(nothing), page.request)
    end
    page.emitted = true
    return page.bootstrap
end

"""
    app_html([page,] app::Bonito.App) -> String
    app_html([page,] callback::Function) -> String

Render a subsession in an explicit `render_page`/`attach_page` scope. The first
fragment includes root bootstrap unless `head_content` already emitted it.
Function arguments are Bonito callbacks returning DOM, with optional session
and request arguments; they are NOT factories returning `App`. The callback
receives the real host request. Offline rendering receives an empty request.
"""
function app_html(page::PageHandle, app::App)
    check_page(page)
    root_html = head_content(page)
    sub = Session(page.root)
    push!(page.fragments, sub)
    try
        html = render_session(sub, app, page.request)
        check_page(page)
        return root_html * html
    catch
        close_logged(sub)
        rethrow()
    end
end
app_html(app::App) = app_html(current_page(), app)
app_html(page::PageHandle, f::Function) = app_html(page, App(f))
app_html(f::Function) = app_html(current_page(), App(f))

"""
    default_app_page_template(; head = "", title = "", body = "") -> String

Minimal standalone document. `head` is the trusted bootstrap, placed in the
body before the app. `title` is escaped. Custom templates accept the same
keywords and must include both trusted fragments without escaping them.
"""
function default_app_page_template(; head::AbstractString = "", title::AbstractString = "", body::AbstractString = "")
    return """
    <!doctype html>
    <html lang="en">
    <head>
    <meta charset="UTF-8">
    <meta name="viewport" content="width=device-width, initial-scale=1.0">
    <title>$(escape_html(title))</title>
    </head>
    <body>$(head)$(body)</body>
    </html>
    """
end

"""
    iframe_for(path; width = "100%", height = "400") -> String

Escaped iframe markup for a standalone app route. `Safe.iframe_for` wraps the
result as trusted HTML for MIME-aware template engines.
"""
function iframe_for(path::AbstractString; width = "100%", height = "400")
    return "<iframe src=\"$(escape_html(path))\" width=\"$(escape_html(string(width)))\" " *
        "height=\"$(escape_html(string(height)))\" frameborder=\"0\"></iframe>"
end

"""
    app_page_html(app; embedding = current_embedding(), request = current_request(),
                  template = default_app_page_template, title = app.title) -> String

Render an independent standalone document. Template errors roll back its entire
page. Function arguments have the same Bonito callback semantics as `app_html`.
"""
function app_page_html(
        app::App; embedding::Embedding = current_embedding(), request = current_request(),
        template = default_app_page_template, title::AbstractString = app.title
    )
    return render_page(embedding; request) do page
        template(; head = head_content(page), title, body = app_html(page, app))
    end
end
app_page_html(f::Function; kw...) = app_page_html(App(f); kw...)
