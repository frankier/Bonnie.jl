module BonnieMakieExt

using Bonnie, WGLMakie
using WGLMakie: Makie
using Bonito: App

Bonnie.figure_page(fig::Makie.FigureLike; kw...) = Bonnie.app_page(App(fig); kw...)
Bonnie.figure_html(fig::Makie.FigureLike) = Bonnie.app_html(App(fig))
Bonnie.figure_html(page::Bonnie.PageHandle, fig::Makie.FigureLike) = Bonnie.app_html(page, App(fig))
Bonnie.figure_page_html(fig::Makie.FigureLike; kw...) = Bonnie.app_page_html(App(fig); kw...)

end
