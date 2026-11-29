# Host-owned stream routing. Authentication can wrap dispatch before upgrade.
using Bonito, Bonnie, HTTP

function main(; port = parse(Int, get(ENV, "PORT", "8081")))
    embedding = Embedding()
    router = HTTP.Router()
    HTTP.register!(router, "GET", "/", req -> app_page(() -> Bonito.Slider(1:10)))
    host_stream = function (stream::HTTP.Stream)
        dispatch(embedding, stream) && return
        return HTTP.streamhandler(router)(stream)
    end
    handler = bonnie_middleware(router, embedding; manage_routing = false, stream_handler = host_stream)
    server = HTTP.listen!(handler, "127.0.0.1", port)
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
