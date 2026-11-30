# Later requests attach to the existing page; no Bonito internals or new socket.
using Bonito, Bonnie, HTTP

const LIVE_FRAGMENTS = Ref(0)
const RENDERS = Ref(0)
function fragment_app()
    RENDERS[] += 1
    index = RENDERS[]
    return App() do session
        LIVE_FRAGMENTS[] += 1
        on_cleanup!(() -> LIVE_FRAGMENTS[] -= 1, session)
        slider = Bonito.Slider(1:10)
        Bonito.DOM.div("Render $index: ", slider, Bonito.DOM.span(slider.value))
    end
end
function handler(req::HTTP.Request)
    path = Bonnie.target_path(req.target)
    if path == "/probe"
        return HTTP.Response(200, string(LIVE_FRAGMENTS[]))
    elseif path == "/fragment"
        try
            html = attach_page(current_embedding(), HTTP.header(req, "X-Bonnie-Page", "")) do page
                app_html(page, fragment_app())
            end
            return HTTP.Response(200, ["Content-Type" => "text/html", "Cache-Control" => "no-store"]; body = html)
        catch err
            err isa PageUnavailable || rethrow()
            return HTTP.Response(err.status, "Reload the full page")
        end
    elseif path == "/"
        return render_page() do page
            html = """
            <!doctype html><html><head><title>Fragments</title></head><body>
            $(head_content(page))
            <button id="replace">Replace fragment</button>
            <div id="panel">$(app_html(page, fragment_app()))</div>
            <script>
            document.getElementById('replace').onclick = async () => {
                const response = await fetch('/fragment', {headers: {'X-Bonnie-Page': '$(page_id(page))'}});
                if (!response.ok) { window.location.reload(); return; }
                const html = await response.text();
                document.getElementById('panel').replaceChildren(document.createRange().createContextualFragment(html));
            };
            </script></body></html>
            """
            HTTP.Response(200, ["Content-Type" => "text/html", "Cache-Control" => "no-store"]; body = html)
        end
    end
    return HTTP.Response(404)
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
