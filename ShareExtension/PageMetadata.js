var ExtensionPreprocessingJS = {
    run: function (arguments) {
        var description = Array.from(document.head?.querySelectorAll("meta[name]") || [])
            .find(function (tag) {
                return tag.getAttribute("name").trim().toLowerCase() === "description" &&
                    tag.getAttribute("content")?.trim();
            });
        arguments.completionFunction({
            url: document.URL,
            title: document.title,
            description: description?.getAttribute("content") || ""
        });
    }
};
