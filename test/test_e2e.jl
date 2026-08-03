# End-to-end browser tests (plan step 7; opt-in via BONNIE_E2E=1): drive the
# widgets of real example servers in a real browser and assert the
# client<->server roundtrip — that proves the JS loaded from our asset route,
# the websocket connected through our route, and messages flow both ways
# (Bonito updates the value label server-side). The mplbed analogue panned
# figures and diffed pixels; asserting DOM + /probe is stronger.

include("browser.jl")

spec_by_id(id) = only(filter(s -> s.id == id, EXAMPLE_SPECS))

# Bonito's Slider is <input type=range> whose index Observable is notified from
# an 'input' listener; setting the 7th index makes the value 7 for the
# examples' 1:10 sliders. Playwright's fill() refuses range inputs, so set the
# value directly and let dispatch_event fire the listener. `target` is a page or
# a frame, so the same driver works inside an iframe.
const SLIDER = "input[type=range]"

function drive_slider!(target; timeout = 2_000)
    eval_on_selector(target, SLIDER, "(el, v) => { el.value = v; }", 7; strict = false)
    dispatch_event(first(locator(target, SLIDER; strict = false)), "input"; timeout)
    return true
end

function click_button!(target; timeout = 2_000)
    click(first(locator(target, "button"; strict = false)); timeout)
    return true
end

# Driving before the Bonito websocket is connected is a silent no-op, so retry
# the drive (the do-block) until `cond` — the server or the DOM — reflects it.
# A drive that raises — the element is not in the DOM yet — is just another
# not-yet.
function drive_until(drive!, cond; timeout = 30.0)
    return wait_for(; timeout) do
        try
            drive!() && cond()
        catch err
            err isa PlaywrightError || rethrow()
            false
        end
    end
end

# The server-side observable: the example's /probe route reports the value the
# server received.
probe(base) = String(HTTP.get("$base/probe"; retry = false).body)

# The client-side observable: Bonito writes the value back into the label.
shows_seven(target) = occursin("7", inner_text(locator(target, "body")))

@testset "e2e ($(e2e_browser()))" begin
    with_browser() do browser
        @testset "basic: slider roundtrip + probe" begin
            with_example(spec_by_id("basic")) do base
                with_page(browser, "$base/") do page
                    @test wait_count(page, SLIDER, 1)
                    # server-side roundtrip: the probe sees the driven value
                    @test drive_until(() -> probe(base) == "7") do
                        drive_slider!(page)
                    end
                    # client-side roundtrip: the value label is updated by the server
                    @test wait_for(() -> shows_seven(page))
                end
            end
        end

        @testset "embed_raw: two fragments both connect" begin
            with_example(spec_by_id("embed_raw")) do base
                with_page(browser, "$base/") do page
                    @test wait_count(page, SLIDER, 2)
                    @test drive_until(() -> shows_seven(page)) do
                        drive_slider!(page)
                    end
                end
            end
        end

        @testset "oxygen templates: fragment + iframe traversal" begin
            with_example(spec_by_id("oxygen_templates")) do base
                with_page(browser, "$base/") do page
                    # fragment app on the host page
                    @test drive_until(() -> shows_seven(page)) do
                        drive_slider!(page)
                    end
                    # app inside the iframe, reached as a frame rather than
                    # through contentDocument (works cross-origin too)
                    frame = content_frame(frame_locator(page, "iframe"))
                    @test wait_count(frame, SLIDER, 1)
                    @test drive_until(() -> shows_seven(frame)) do
                        drive_slider!(frame)
                    end
                end
            end
        end

        if get(ENV, "BONNIE_E2E_WGLMAKIE", "") == "1"
            @testset "wglmakie: button + canvas" begin
                with_example(spec_by_id("wglmakie_streaming")) do base
                    with_page(browser, "$base/") do page
                        @test wait_count(page, "canvas", 1; timeout = 60)
                        @test drive_until(() -> probe(base) != "0"; timeout = 60) do
                            click_button!(page)
                        end
                    end
                end
            end
        end
    end
end
