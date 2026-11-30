mutable struct EmbeddedAssetServer <: AbstractAssetServer
    embedding::Embedding
    keys::Set{String}
    closed::Bool
end
EmbeddedAssetServer(e::Embedding) = EmbeddedAssetServer(e, Set{String}(), false)
Base.similar(s::EmbeddedAssetServer) = EmbeddedAssetServer(s.embedding)
Bonito.setup_asset_server(::EmbeddedAssetServer) = nothing

function asset_url(s::EmbeddedAssetServer, asset::AbstractAsset)
    e = s.embedding
    return lock(e.lock) do
        (e.closed || s.closed) && throw(InvalidStateException("asset server is closed", :closed))
        Bonito.is_online(asset) && return Bonito.online_path(asset)
        module_asset = asset isa Bonito.Asset && asset.es6module
        key = (module_asset ? asset.content_hash[] * "-" : "") * Bonito.unique_file_key(asset)
        if !(key in s.keys)
            entry = get!(e.assets, key) do
                # Module URLs are immutable. Snapshot a bundle once per hash
                # so a later rebundle cannot change bytes behind an old URL.
                stored = module_asset && !isempty(asset.bundle_data) ?
                    Bonito.BinaryAsset(Bonito.bundle_data_snapshot(asset), Bonito.file_mimetype(Bonito.local_path(asset))) : asset
                AssetEntry(stored, 0, Inf)
            end
            entry.references += 1
            entry.expires = Inf
            push!(s.keys, key)
        end
        suffix = asset isa Bonito.Asset && asset.es6module ? "?" * asset.content_hash[] : ""
        return e.prefix * "/assets/" * segment(key) * suffix
    end
end

Bonito.url(s::EmbeddedAssetServer, asset::AbstractAsset) = asset_url(s, asset)
function Bonito.url(s::EmbeddedAssetServer, asset::Bonito.Asset)
    # A rebundle updates hash and bytes together. Keep them consistent while
    # choosing an immutable URL and taking its registry snapshot.
    return lock(() -> asset_url(s, asset), asset.bundle_lock)
end

function Base.close(s::EmbeddedAssetServer)
    e = s.embedding
    lock(e.lock) do
        s.closed && return
        s.closed = true
        for key in s.keys
            entry = get(e.assets, key, nothing)
            isnothing(entry) && continue
            entry.references -= 1
            entry.references == 0 && (entry.expires = time() + e.asset_grace)
        end
        empty!(s.keys)
        ensure_sweeper!(e)
    end
    return
end

function serve_asset_response(e::Embedding, req::HTTP.Request, key::AbstractString)
    # Take a strong reference: a concurrent last release cannot invalidate an
    # asset response already in flight.
    asset = lock(e.lock) do
        entry = get(e.assets, key, nothing)
        isnothing(entry) ? nothing : entry.asset
    end
    isnothing(asset) && return HTTP.Response(404)
    if asset isa Bonito.BinaryAsset
        return Bonito.serve_asset(req, asset.data, nothing, asset.mime, Bonito.cache_control_for(asset))
    elseif asset isa Bonito.Asset
        path = Bonito.local_path(asset)
        if !isempty(asset.bundle_data)
            return Bonito.serve_asset(
                req, Bonito.bundle_data_snapshot(asset), nothing,
                Bonito.file_mimetype(path), Bonito.cache_control_for(asset)
            )
        elseif isfile(path)
            return Bonito.serve_asset(
                req, nothing, path, Bonito.file_mimetype(path),
                Bonito.cache_control_for(asset)
            )
        end
    end
    return HTTP.Response(404)
end
