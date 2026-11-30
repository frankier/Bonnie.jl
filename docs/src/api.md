# API

## Pages and fragments

```@docs
app_page
app_html
app_page_html
head_content
default_app_page_template
iframe_for
figure_page
figure_html
figure_page_html
```

## Embedding and lifecycle

```@docs
Embedding
TransportPolicy
render_page
attach_page
PageHandle
PageUnavailable
page_id
stats
sweep!
on_cleanup!
own!
```

## Middleware, routing and context

```@docs
bonnie_middleware
dispatch
with_bonnie
current_embedding
current_request
current_page
get_native_app
url_path_for
MissingBonnieContext
setup!
```

## Trusted-markup variants

```@docs
Bonnie.Safe
```
