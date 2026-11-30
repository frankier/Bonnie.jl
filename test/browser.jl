# Browser driver for the e2e suite, on top of Playwright.jl. Playwright manages
# the driver and the browsers itself, so there is no CHROME_BIN probing, no
# websocket bookkeeping and no Chromium lock-in — BONNIE_E2E_BROWSER=firefox
# drives the same tests through Gecko. Driver-agnostic assertions stay in
# test_e2e.jl.

using Playwright

# Which engine to drive: chromium (default) or firefox.
e2e_browser() = Symbol(get(ENV, "BONNIE_E2E_BROWSER", "chromium"))

# How long an action or an assertion may take before it is a failure. Set once
# on the context; every locator, expect and retry_until below inherits it, so
# the suite carries no per-call timeout except where it deliberately overrides.
e2e_timeout() = parse(Int, get(ENV, "BONNIE_E2E_TIMEOUT", "15000"))

# One option set drives both engines: Playwright ignores the options that mean
# nothing to the engine it is launching, so there is nothing to partition.
const LAUNCH_OPTIONS = (;
    # What containerised CI running as root needs.
    chromium_sandbox = false,
    args = ["--disable-dev-shm-usage"],
    # WGLMakie's first frame can take longer than Firefox's 10 s slow-script
    # limit, which kills the script and leaves the Bonito spinner up forever
    # 0 disables the limit.
    firefox_user_prefs = Dict("dom.max_script_run_time" => 0),
)

"""
    with_browser(f)

Launch the configured engine, call `f(browser)` and shut both the browser and
the Playwright driver down afterwards, exception or not.
"""
function with_browser(f)
    return playwright() do pw
        browser = launch(getfield(pw, e2e_browser()); headless = true, LAUNCH_OPTIONS...)
        try
            f(browser)
        finally
            close!(browser)
        end
    end
end

"""
    with_example_page(f, browser, url)

Open `url` in a fresh page in its own context, run `f(page)`, and assert on the
way out that the app produced no uncaught page errors and no console errors —
a silently broken app used to be invisible unless it happened to break a polled
assertion. The context is disposed afterwards.

`BONNIE_E2E_ARTIFACTS` names a directory to dump a screenshot, the console log
and the page errors into, one subdirectory per page.
"""
function with_example_page(f, browser, url::AbstractString)
    ctx = new_context(browser)
    set_default_timeout!(ctx, e2e_timeout())
    # Cold example servers render their first page slowly; navigation gets its
    # own, longer budget.
    set_default_navigation_timeout!(ctx, 60_000)
    dir = get(ENV, "BONNIE_E2E_ARTIFACTS", "")
    # The dump is unconditional when asked for: assertions here are `@test`s,
    # which record a failure without throwing, so :failure would never fire.
    artifacts = isempty(dir) ? nothing :
        joinpath(dir, replace(url, r"[^A-Za-z0-9]" => "_"))
    artifacts_on = artifacts === nothing ? :failure : :always
    return try
        with_page(ctx, url; artifacts, artifacts_on) do page
            try
                f(page)
            finally
                check_clean(page, url)
            end
        end
    finally
        close!(ctx)
    end
end

# Page errors and console errors are failures, not warnings; the messages are
# logged as well so a red CI run is diagnosable from its log alone. Both
# getters are no-throw on a page that has already gone, which is what makes
# them safe here.
function check_clean(page, url)
    errors = page_errors(page)
    isempty(errors) || @warn "uncaught page errors" url errors = [e.message for e in errors]
    @test isempty(errors)
    console = filter(m -> m.type == "error", console_messages(page))
    isempty(console) || @warn "console errors" url errors = [m.text for m in console]
    @test isempty(console)
    return
end
