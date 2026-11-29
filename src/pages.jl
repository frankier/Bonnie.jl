"""
    app_page(app; status = 200, headers = [], kw...) -> HTTP.Response

Render an independent standalone HTML response. Remaining keywords go to
`app_page_html`. Its HTML contains per-page capabilities and must not be shared
through caches. Caller headers can override the default response headers.
"""
function app_page(app::App; status::Integer = 200, headers = Pair{String, String}[], kw...)
    response = HTTP.Response(
        status, ["Content-Type" => "text/html; charset=utf-8", "Cache-Control" => "no-store"];
        body = app_page_html(app; kw...)
    )
    for (name, value) in headers
        HTTP.setheader(response, name => value)
    end
    return response
end
app_page(f::Function; kw...) = app_page(App(f); kw...)
