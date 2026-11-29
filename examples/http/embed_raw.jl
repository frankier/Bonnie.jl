# Explicit page composition: two apps, one transport, caller-owned template.
using Bonito, Bonnie, HTTP

const LAST_VALUES = [Bonito.Observable(0), Bonito.Observable(0)]
function slider_app(index)
    return App() do session
        slider = Bonito.Slider(1:10)
        Bonito.on(session, slider.value) do value
            LAST_VALUES[index][] = value
        end
        Bonito.DOM.div(slider, Bonito.DOM.span(slider.value); id = "app-$index")
    end
end
function handler(req::HTTP.Request)
    path = Bonnie.target_path(req.target)
    path == "/probe" && return HTTP.Response(200, join(getindex.(LAST_VALUES), ","))
    path == "/" || return HTTP.Response(404)
    return render_page() do page
        html = """
        <!doctype html><html><head><title>Two apps</title></head><body>
        $(head_content(page))
        <h1>First app</h1>$(app_html(page, slider_app(1)))
        <h1>Second app</h1>$(app_html(page, slider_app(2)))
        </body></html>
        """
        HTTP.Response(200, ["Content-Type" => "text/html; charset=utf-8", "Cache-Control" => "no-store"]; body = html)
    end
end
function main(; port = parse(Int, get(ENV, "PORT", "8081")))
    embedding = Embedding()
    server = HTTP.listen!(bonnie_middleware(handler, embedding), "127.0.0.1", port)
    return (; embedding, server)
end
if abspath(PROGRAM_FILE) == @__FILE__
    handle = main()
    try
        wait(handle.server)
    finally
        foreach(close, handle)
    end
end
