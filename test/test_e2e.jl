include("browser.jl")

spec_by_id(id) = only(filter(s -> s.id == id, EXAMPLE_SPECS))

const SLIDER = "input[type=range]"

sliders(target) = locator(target, SLIDER; strict = false)

# Driving before the Bonito websocket is connected is a silent no-op. Bonito
# publishes the connection on the document's window (`window.Bonito`), so the
# suite waits for it rather than retrying a blind drive. `target` is a page or
# a frame: an iframe is its own document with its own connection.
bonito_ready(target) =
    wait_for_function(target, "() => window.Bonito?.can_send_to_julia() === true")

# Bonito's Slider is <input type=range> whose index Observable is notified from
# an 'input' listener; setting the 7th index makes the value 7 for the
# examples' 1:10 sliders. Playwright's fill() refuses range inputs, so set the
# value and fire the listener ourselves — one round trip on the locator.
drive_slider!(target; index = 1, value = 7) = evaluate(
    nth(sliders(target), index),
    "(el, v) => { el.value = v; el.dispatchEvent(new Event('input')); }",
    value,
)

click_button!(target) = click!(first(locator(target, "button"; strict = false)))

# The server-side observable: the example's /probe route reports the value the
# server received. The predicate is an HTTP call against a server that may
# still be warming up, so a throw is a not-yet rather than a broken test; and
# `on_timeout = :false` keeps the failure a Fail rather than an Error.
probes(base, want; timeout = e2e_timeout()) =
    retry_until(; timeout, on_timeout = :false, on_error = :retry) do
    want(String(HTTP.get("$base/probe"; retry = false).body))
end

# The client-side observable: Bonito writes the value back into the label.
shows_seven(target) = expect(locator(target, "body"); to_contain_text = "7")

@testset "e2e ($(e2e_browser()))" begin
    with_browser() do browser
        @testset "basic: slider roundtrip + probe" begin
            with_example(spec_by_id("basic")) do base
                with_example_page(browser, "$base/") do page
                    expect(sliders(page); to_have_count = 1)
                    bonito_ready(page)
                    drive_slider!(page)
                    # server-side roundtrip: the probe sees the driven value
                    @test probes(base, ==("7"))
                    # client-side roundtrip: the value label is updated by the server
                    shows_seven(page)
                end
            end
        end

        @testset "embed_raw: two fragments both connect" begin
            with_example(spec_by_id("embed_raw")) do base
                with_example_page(browser, "$base/") do page
                    expect(sliders(page); to_have_count = 2)
                    bonito_ready(page)
                    drive_slider!(page; index = 1, value = 7)
                    drive_slider!(page; index = 2, value = 9)
                    @test probes(base, ==("7,9"))
                    expect(locator(page, "#app-1"); to_contain_text = "7")
                    expect(locator(page, "#app-2"); to_contain_text = "9")
                end
            end
        end

        @testset "fragment replacement disposes old sessions" begin
            with_example(spec_by_id("fragments")) do base
                with_example_page(browser, "$base/") do page
                    bonito_ready(page)
                    for i in 2:5
                        click!(locator(page, "#replace"))
                        expect(locator(page, "#panel"); to_contain_text = "Render $i")
                        drive_slider!(page)
                        expect(locator(page, "#panel"); to_contain_text = "7")
                        @test probes(base, ==("1"))
                    end
                end
            end
        end

        @testset "oxygen templates: fragment + iframe traversal" begin
            with_example(spec_by_id("oxygen_templates")) do base
                with_example_page(browser, "$base/") do page
                    # fragment app on the host page
                    expect(sliders(page); to_have_count = 1)
                    bonito_ready(page)
                    drive_slider!(page)
                    shows_seven(page)
                    # app inside the iframe, reached as a frame rather than
                    # through contentDocument (works cross-origin too)
                    frame = content_frame(frame_locator(page, "iframe"))
                    expect(sliders(frame); to_have_count = 1)
                    bonito_ready(frame)
                    drive_slider!(frame)
                    shows_seven(frame)
                end
            end
        end

        if get(ENV, "BONNIE_E2E_WGLMAKIE", "") == "1"
            @testset "wglmakie: button + canvas" begin
                with_example(spec_by_id("wglmakie_streaming")) do base
                    with_example_page(browser, "$base/") do page
                        # The cold-start first paint genuinely takes ~40 s, so
                        # this one assertion outlives the context default.
                        expect(
                            locator(page, "canvas"; strict = false);
                            to_have_count = 1, timeout = 60_000
                        )
                        bonito_ready(page)
                        canvas = first(locator(page, "canvas"; strict = false))
                        before = screenshot_bytes(canvas)
                        @test length(before) > 1000
                        click_button!(page)
                        @test probes(base, !=("0"); timeout = 60_000)
                        @test retry_until(; timeout = 60_000, on_timeout = :false) do
                            screenshot_bytes(canvas) != before
                        end
                    end
                end
            end
        end
    end
end
