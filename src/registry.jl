"""
    TransportPolicy(; check_origin = nothing, maxframesize = 64 * 1024^2,
                      maxfragmentation = 1024)

WebSocket policy shared by every adapter. `nothing` uses HTTP's same-origin
check; provide a callback accepting the handshake request to customize it.
Limits apply to incoming frames and fragmentation. All limits must be positive.
"""
struct TransportPolicy{F}
    check_origin::F
    maxframesize::Int
    maxfragmentation::Int
end
function TransportPolicy(;
        check_origin = nothing, maxframesize::Integer = 64 * 1024^2,
        maxfragmentation::Integer = 1024
    )
    maxframesize > 0 || throw(ArgumentError("maxframesize must be positive"))
    maxfragmentation > 0 || throw(ArgumentError("maxfragmentation must be positive"))
    return TransportPolicy(check_origin, Int(maxframesize), Int(maxfragmentation))
end

mutable struct AssetEntry
    asset::AbstractAsset
    references::Int
    expires::Float64
end

"""
    Embedding(; prefix = "/bonito", session_ttl = 300, reconnect_window = 30,
              fragment_ttl = 60, asset_grace = 5, sweep_interval = 15,
              cleanup_policy = Bonito.DefaultCleanupPolicy(...),
              transport = TransportPolicy(), authorize = (request, id) -> true,
              status_page_auth = nothing)

Owns all sessions, asset leases, and the sweeper for one mount. Times are in
seconds. `session_ttl` expires pages that never connect; `fragment_ttl` expires
fragments that never initialize, even on connected pages. Unreferenced assets
remain available for `asset_grace` to cover late browser fetches.

`authorize(request, page_id)` guards both WebSocket handshakes and attachment
from later HTTP requests. By default a page ID is a bearer capability. The
optional status endpoint requires `status_page_auth(request) === true`.

`close(embedding)` is terminal and idempotent. Registries are private and always
owned; sharing an embedding shares its lifetime. The host HTTP server remains
owned by the caller. Use `stats` for monitoring rather than registry access.
"""
mutable struct Embedding
    const prefix::String
    const lock::ReentrantLock
    const roots::Dict{String, Session}
    const pending::Dict{String, Tuple{Session, Float64}}
    const leases::Dict{String, Int}
    const assets::Dict{String, AssetEntry}
    const cleanup_policy::Bonito.CleanupPolicy
    const session_ttl::Float64
    const fragment_ttl::Float64
    const asset_grace::Float64
    const sweep_interval::Float64
    const transport::TransportPolicy
    const authorize::Any
    const status_page_auth::Any
    const created::Float64
    sweeper::Union{Nothing, Timer}
    closed::Bool
end

function Embedding(;
        prefix::AbstractString = DEFAULT_PREFIX, session_ttl::Real = 300,
        reconnect_window::Real = 30, fragment_ttl::Real = 60,
        asset_grace::Real = 5, sweep_interval::Real = 15,
        cleanup_policy::Bonito.CleanupPolicy = Bonito.DefaultCleanupPolicy(
            duration(session_ttl, :session_ttl), duration(reconnect_window, :reconnect_window) / 3600
        ),
        transport::TransportPolicy = TransportPolicy(),
        authorize = (request, id) -> true, status_page_auth = nothing
    )
    duration(session_ttl, :session_ttl)
    duration(reconnect_window, :reconnect_window)
    return Embedding(
        normalize_prefix(prefix), ReentrantLock(), Dict{String, Session}(),
        Dict{String, Tuple{Session, Float64}}(), Dict{String, Int}(), Dict{String, AssetEntry}(),
        cleanup_policy, duration(session_ttl, :session_ttl), duration(fragment_ttl, :fragment_ttl), duration(asset_grace, :asset_grace),
        duration(sweep_interval, :sweep_interval; positive = true), transport, authorize,
        status_page_auth, time(), nothing, false
    )
end

Base.isopen(e::Embedding) = lock(() -> !e.closed, e.lock)
check_open(e::Embedding) = isopen(e) || throw(InvalidStateException("embedding is closed", :closed))
lookup(e::Embedding, id::AbstractString) = lock(() -> get(e.roots, id, nothing), e.lock)
expired(e::Embedding, root::Session) = Bonito.should_cleanup(e.cleanup_policy, root) ||
    (!isready(root.connection_ready) && time() - root.closing_time >= e.session_ttl)


# Registry lock is never held while acquiring a session's deletion lock.
function ensure_sweeper!(e::Embedding)
    e.closed && return
    isnothing(e.sweeper) || return
    return e.sweeper = Timer(e.sweep_interval; interval = e.sweep_interval) do _
        try
            sweep!(e)
        catch err
            @warn "Bonnie sweeper failed" exception = (err, catch_backtrace())
        end
    end
end

function close_logged(resource)
    try
        close(resource)
    catch err
        @warn "Bonnie cleanup failed" exception = (err, catch_backtrace())
    end
    return
end

"""
    stats(embedding)

Snapshot of open state and counts of root sessions, pending fragments, asset
entries, active asset leases, and sweep timers. Retiring assets count as entries
until their grace period ends. Counts are protected by the embedding lock.
"""
stats(e::Embedding) = lock(e.lock) do
    (;
        open = !e.closed, sessions = length(e.roots), pending = length(e.pending),
        assets = length(e.assets), asset_leases = sum(a.references for a in values(e.assets); init = 0),
        timers = isnothing(e.sweeper) ? 0 : 1,
    )
end

function unregister!(e::Embedding, root::Session)
    lock(e.lock) do
        delete!(e.roots, root.id)
        delete!(e.leases, root.id)
        filter!(p -> Bonito.root_session(first(p.second)) !== root, e.pending)
    end
    return
end

"""
    sweep!(embedding) -> Int

Expire abandoned pages/fragments and release retired assets. Returns the number
of sessions closed. Safe to call alongside the automatic timer and requests.
"""
function sweep!(e::Embedding)
    roots, pending = lock(e.lock) do
        (collect(values(e.roots)), collect(values(e.pending)))
    end
    victims = Session[]
    for root in roots
        Bonito.lock_unwedged(root.connection.handler; guard = root.deletion_lock) do
            should_expire = expired(e, root)
            lock(e.lock) do
                get(e.roots, root.id, nothing) === root || return
                get(e.leases, root.id, 0) == 0 || return
                if should_expire || Bonito.isclosed(root)
                    delete!(e.roots, root.id)
                    push!(victims, root)
                end
            end
        end
    end
    for (sub, expires) in pending
        root = Bonito.root_session(sub)
        Bonito.lock_unwedged(root.connection.handler; guard = root.deletion_lock) do
            lock(e.lock) do
                haskey(e.pending, sub.id) || return
                get(e.leases, root.id, 0) == 0 || return
                if Bonito.isclosed(sub) || isready(sub.connection_ready)
                    delete!(e.pending, sub.id)
                elseif time() >= expires
                    delete!(e.pending, sub.id)
                    push!(victims, sub)
                end
            end
        end
    end
    foreach(close_logged, victims)
    lock(e.lock) do
        filter!(p -> p.second.references > 0 || p.second.expires > time(), e.assets)
        if isempty(e.roots) && isempty(e.pending) && isempty(e.assets) && !isnothing(e.sweeper)
            close(e.sweeper)
            e.sweeper = nothing
        end
    end
    return length(victims)
end

function Base.close(e::Embedding)
    roots = lock(e.lock) do
        e.closed && return Session[]
        e.closed = true
        isnothing(e.sweeper) || close(e.sweeper)
        e.sweeper = nothing
        roots = collect(values(e.roots))
        empty!(e.roots)
        empty!(e.pending)
        empty!(e.leases)
        empty!(e.assets)
        roots
    end
    # End transports before acquiring Bonito's teardown locks: a slow peer can
    # otherwise hold a send (and its deletion lock) indefinitely.
    for root in roots
        socket = @atomic root.connection.handler.socket
        isnothing(socket) || socket.close_transport!()
    end
    foreach(close_logged, roots)
    return
end

"""
    on_cleanup!(callback, session)

Run a callback once when the Bonito session closes, or immediately if it is
already closed. Registration is atomic with session teardown. Use this for
cooperative cancellation of background tasks. Disconnect during the reconnect
window does not close the session.
"""
function on_cleanup!(f, session::Session)
    registered = lock(Bonito.root_session(session).deletion_lock) do
        Bonito.isclosed(session) && return false
        Bonito.on(_ -> f(), session.on_close)
        return true
    end
    registered || f()
    return
end

"""
    own!(session, resource) -> resource

Close a timer or other closeable resource when the session closes. A resource
registered after session closure is closed immediately. Observable listeners
should use Bonito's `on(callback, session, observable)` / `onany` instead.
"""
function own!(session::Session, resource)
    on_cleanup!(() -> close(resource), session)
    return resource
end
