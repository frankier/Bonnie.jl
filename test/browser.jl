# Browser driver for the e2e suite, on top of Playwright.jl. Replaces the
# hand-rolled CDP client this file used to be (test/cdp.jl): Playwright manages
# the driver and the browsers itself, so there is no CHROME_BIN probing, no
# websocket bookkeeping and no Chromium lock-in — BONNIE_E2E_BROWSER=firefox
# drives the same tests through Gecko. Driver-agnostic assertions stay in
# test_e2e.jl.

using Playwright

# Which engine to drive: chromium (default) or firefox.
e2e_browser() = Symbol(get(ENV, "BONNIE_E2E_BROWSER", "chromium"))

function launch_options(kind::Symbol)
    kind === :firefox && return (;
        # WGLMakie's first frame can take longer than Firefox's 10 s
        # slow-script limit, which kills the script and leaves the Bonito
        # spinner up forever (wgl_issue.md). 0 disables the limit.
        firefox_user_prefs = Dict("dom.max_script_run_time" => 0),)
    # What containerised CI running as root needs.
    return (; chromium_sandbox = false, args = ["--disable-dev-shm-usage"])
end

"""
    with_browser(f)

Launch the configured engine, call `f(browser)` and shut both the browser and
the Playwright driver down afterwards, exception or not.
"""
function with_browser(f)
    playwright() do pw
        kind = e2e_browser()
        browser = launch(getfield(pw, kind); headless = true, launch_options(kind)...)
        try
            f(browser)
        finally
            close(browser)
        end
    end
end

"""
    with_page(f, browser, url)

Open `url` in a fresh page in its own context and run `f(page)`; the context is
disposed afterwards. Uncaught page errors and console errors are reported on
the way out — a silently broken app used to be invisible unless it happened to
break a polled assertion.
"""
function with_page(f, browser, url::AbstractString; timeout = 60_000)
    ctx = new_context(browser)
    page = new_page(ctx)
    try
        goto(page, url; timeout)
        f(page)
    finally
        report_diagnostics(page, url)
        close(ctx)
    end
end

function report_diagnostics(page, url)
    errors = page_errors(page)
    isempty(errors) || @warn "uncaught page errors" url errors = [e.message for e in errors]
    console = filter(m -> m.type == "error", console_messages(page))
    isempty(console) || @warn "console errors" url errors = [m.text for m in console]
    # Screenshots are the artifact CI wants when a headless run fails.
    dir = get(ENV, "BONNIE_E2E_ARTIFACTS", "")
    if !isempty(dir)
        mkpath(dir)
        screenshot(page; path = joinpath(dir, replace(url, r"[^A-Za-z0-9]" => "_") * ".png"))
    end
    return
end

"""
    poll_js(page, expression; timeout = 15) -> Bool

Evaluate `expression` (which must yield a boolean) in `page` until it is true.
Kept for conditions that have no locator equivalent; prefer `wait_count`.
"""
poll_js(target, expression::AbstractString; timeout = 15.0) =
    wait_for(; timeout) do
        evaluate(target, expression) === true
    end

"""
    wait_count(target, selector, n; timeout = 15) -> Bool

Wait until `selector` matches exactly `n` elements in `target` (a page or a
frame). Playwright has no auto-retrying assertions yet, so the retry is ours.
"""
wait_count(target, selector::AbstractString, n::Integer; timeout = 15.0) =
    wait_for(; timeout) do
        count(locator(target, selector; strict = false)) == n
    end
