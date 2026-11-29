const DEFAULT_PREFIX = "/bonito"

target_path(target::AbstractString) = String(URI(target).path)
segment(value) = escapeuri(string(value))
escape_html(s::AbstractString) =
    replace(s, '&' => "&amp;", '<' => "&lt;", '>' => "&gt;", '"' => "&quot;")

function normalize_prefix(prefix::AbstractString)
    startswith(prefix, "/") || throw(ArgumentError("prefix must be an absolute path"))
    any(c -> c in ('?', '#', '\\'), prefix) && throw(ArgumentError("prefix must be a URL path"))
    parts = filter(!isempty, split(prefix, '/'))
    isempty(parts) && throw(ArgumentError("prefix must contain a path segment"))
    decoded = unescapeuri.(parts)
    any(p -> p in (".", "..") || occursin('/', p) || occursin('\\', p), decoded) &&
        throw(ArgumentError("invalid prefix segment"))
    return "/" * join(segment.(decoded), "/")
end

function duration(value::Real, name; positive = false)
    v = Float64(value)
    (isfinite(v) && (positive ? v > 0 : v >= 0)) ||
        throw(ArgumentError("$name must be finite and $(positive ? "positive" : "nonnegative")"))
    return v
end
