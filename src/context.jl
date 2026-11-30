"""No embedding is in scope; use `with_bonnie`, middleware, or an explicit embedding."""
struct MissingBonnieContext <: Exception end
Base.showerror(io::IO, ::MissingBonnieContext) =
    print(io, "No Bonnie embedding in scope. Pass embedding explicitly or use with_bonnie/middleware.")

"""
    PageUnavailable(status, id)

An attachment target is absent/expired (410), unauthorized (403), or its
embedding is closed (503). Catch this in a host route to choose a full-page
reload or another framework-specific response. Bonnie never silently replaces
an existing page connection when attachment fails.
"""
struct PageUnavailable <: Exception
    status::Int
    id::String
end
Base.showerror(io::IO, e::PageUnavailable) = print(io, "Bonnie page unavailable ($(e.status)): $(e.id)")

"""
    PageHandle

A render scope passed to `render_page` or `attach_page`. Owns a root session
(or borrows an existing root for attachment). Render fragments only while its
callback is active; `page_id` remains usable afterwards. The request reference
is cleared when the scope finishes. Do not share a page across rendering tasks.
"""
mutable struct PageHandle
    embedding::Embedding
    root::Session
    request::Union{Nothing, HTTP.Request}
    bootstrap::Union{Nothing, String}
    emitted::Bool
    active::Bool
    attached::Bool
    fragments::Vector{Session}
    task::Task
end

const CURRENT_EMBEDDING = ScopedValue{Union{Nothing, Embedding}}(nothing)
const CURRENT_REQUEST = ScopedValue{Union{Nothing, HTTP.Request}}(nothing)
const CURRENT_PAGE = ScopedValue{Union{Nothing, PageHandle}}(nothing)
const CURRENT_NATIVE_APP = ScopedValue{Any}(nothing)

"""
    current_embedding() -> Embedding

Current middleware/`with_bonnie` embedding. Throws `MissingBonnieContext` if absent.
"""
function current_embedding()
    e = CURRENT_EMBEDDING[]
    isnothing(e) && throw(MissingBonnieContext())
    return e
end

"""
    current_request() -> Union{Nothing, HTTP.Request}

Host request in the current scope. Offline rendering has no request.
"""
current_request() = CURRENT_REQUEST[]

"""
    current_page() -> PageHandle

Active explicit page render scope. Use `render_page` for template fragments.
"""
function current_page()
    page = CURRENT_PAGE[]
    isnothing(page) && throw(ArgumentError("app_html/head_content require render_page or attach_page"))
    check_page(page)
    return page
end

function check_page(page::PageHandle)
    page.active || throw(InvalidStateException("page render scope has finished", :closed))
    page.task === current_task() || throw(ArgumentError("render a page on its owning task"))
    check_open(page.embedding)
    Bonito.isclosed(page.root) && throw(PageUnavailable(410, page.root.id))
    return
end

"""
    with_bonnie(callback, embedding; request = nothing, native_app = nothing)

Establish embedding and request scope without creating a page. This behaves
identically inside middleware and during offline rendering. Use `render_page`
for multiple template fragments; standalone `app_page` always creates its own
independent page. Nested embeddings cannot accidentally reuse an outer page.
"""
function with_bonnie(f, e::Embedding; request::Union{Nothing, HTTP.Request} = nothing, native_app = nothing)
    check_open(e)
    return with(
        f, CURRENT_EMBEDDING => e, CURRENT_REQUEST => request,
        CURRENT_NATIVE_APP => native_app, CURRENT_PAGE => nothing
    )
end

"""
    get_native_app()

Host framework app module in the current scope, or `nothing`.
"""
get_native_app() = CURRENT_NATIVE_APP[]

"""
    page_id(page = current_page()) -> String

Opaque root page identifier. Pass it back with later fragment requests and use
`attach_page` to authorize and resolve it. With default authorization this ID
is a bearer capability; do not expose it to other users or cache page HTML.
"""
page_id(page::PageHandle = current_page()) = page.root.id
