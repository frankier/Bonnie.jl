# Bonnie.jl

Embed interactive, server-side [Bonito.jl](https://github.com/SimonDanisch/Bonito.jl)
apps — including WGLMakie figures — in web applications built on
[HTTP.jl](https://github.com/JuliaWeb/HTTP.jl) 2.x, **without Bonito opening
its own port**. The host server serves Bonito's assets and per-session
websockets under a prefix (default `/bonito`): one port, one auth story, one
reverse-proxy config. Mirrors the structure of
[mplbed](https://github.com/frankier/mplbed/).

```julia
using HTTP, Bonito, Bonnie

embedding = Embedding()

index(req) = app_page(App() do
    slider = Bonito.Slider(1:10)
    Bonito.DOM.div(slider, Bonito.DOM.div(slider.value))
end)

server = HTTP.listen!(bonnie_middleware(index, embedding), "127.0.0.1", 8080)
try
    wait(server)
finally
    close(embedding)   # terminal: ends sessions and transports before server drain
    close(server)
end
```

Also ships an [Oxygen.jl](https://github.com/OxygenFramework/Oxygen.jl)
integration (`setup!(Val(:oxygen))`, package extension) and
`figure_page`/`figure_html` for WGLMakie figures:

```julia
using Oxygen, Bonito, Bonnie

integration = setup!(Val(:oxygen))

@get "/" req -> app_page(() -> Bonito.Slider(1:10))

serve(middleware = [integration.middleware])   # terminate() closes the integration
```

For templates, compose explicitly with `render_page`; later partial requests
attach to the existing page with `attach_page`:

```julia
render_page(embedding; request = req) do page
    head = head_content(page)
    body = app_html(page, app_a()) * app_html(page, app_b())
    my_template(; head, body, page_id = page_id(page))
end
```

See [the guide](docs/src/index.md), [API](docs/src/api.md), and
[examples](docs/src/examples.md) for authorization, partial updates, manual
stream routing, transport limits, and ownership. This API intentionally
replaces the earlier context/router API. HTTP 1.x is not supported. Bonito's
private embedding interfaces are bounded to the tested 5.3 minor series.

## Tests

```sh
julia --project=. -e 'using Pkg; Pkg.test()'
BONNIE_E2E=1 julia --project=. -e 'using Pkg; Pkg.test()'
julia --project=examples/wglmakie test/test_wglmakie.jl
```

Browser tests use Playwright.jl (a test-only dependency). Install its driver
and browser using the playwright-julia checkout's `bin/install.jl`; put that
checkout under `$TMPDIR` or another disk-backed scratch directory. Set
`BONNIE_E2E_BROWSER=firefox` to select Firefox, `BONNIE_E2E_WGLMAKIE=1` for
rendered WGLMakie coverage, and `BONNIE_E2E_ARTIFACTS` for diagnostics.
Artifacts and subprocess logs use disk-backed scratch through `TMPDIR`.

Status: pre-release. Bonito is pinned tightly (canary tests cover the
non-public embedding surface); Oxygen 1.11 is a registered dependency, no fork
needed.
