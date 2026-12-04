import asyncio
import httpx

from services import inline_ui_photo as photos


def commons_page(index=1, **overrides):
    info = {
        "mime": "image/jpeg", "thumburl": f"https://thumb.wikimedia.org/thumb/cat{index}.jpg",
        "url": "https://upload.wikimedia.org/cat.jpg",
        "descriptionurl": "https://commons.wikimedia.org/wiki/File:Cat.jpg",
        "width": 1200, "height": 800, "thumbwidth": 500, "thumbheight": 333,
        "extmetadata": {
            "Artist": {"value": '<a href="https://example.org">[user name] &amp; [AI name]</a>'},
            "LicenseShortName": {"value": "CC BY 4.0"},
            "LicenseUrl": {"value": "http://creativecommons.org/licenses/by/4.0/"},
            "ImageDescription": {"value": "<p>A <b>cat</b> poses.</p>"},
        }, **overrides,
    }
    return {"index": index, "title": "File:Tabby Cat.jpg", "imageinfo":[info]}


def openverse_photo():
    return {
        "source":"flickr", "foreign_landing_url":"https://www.flickr.com/photos/test/10/",
        "thumbnail":"https://api.openverse.org/v1/images/test/thumb/",
        "url":"https://live.staticflickr.com/test.jpg", "title":"Calico cat",
        "creator":"Photographer", "license":"by-sa", "license_version":"4.0",
        "license_url":"https://creativecommons.org/licenses/by-sa/4.0/",
        "width":1024, "height":760, "mature": False,
    }


def run(handler):
    async def search():
        async with httpx.AsyncClient(transport=httpx.MockTransport(handler)) as client:
            return await photos._search(client, "calico kitten")
    return asyncio.run(search())


def jpeg():
    return httpx.Response(206,headers={"Content-Type":"image/jpeg"},content=bytes.fromhex("ffd8ffe10008457869660000"))


def test_ranked_attributed_verified_previews():
    def handler(req):
        if req.url.host=="commons.wikimedia.org":
            assert "calico kitten" in req.url.params["gsrsearch"] and req.url.params["gsrnamespace"]=="6"
            return httpx.Response(200,json={"query":{"pages":[commons_page(2),commons_page(1)]}})
        assert req.url.host=="thumb.wikimedia.org" and req.headers["range"]=="bytes=0-31"
        return jpeg()
    result=run(handler)
    assert result["provider"]=="Wikimedia Commons"
    first, second=result["photos"]
    assert first["thumburl"].endswith("cat1.jpg") and second["thumburl"].endswith("cat2.jpg")
    assert first["author"]=="[user name] & [AI name]" and first["description"]=="A cat poses."
    assert first["license"]=="CC BY 4.0" and first["license_url"]=="https://creativecommons.org/licenses/by/4.0/"
    assert first["source_url"].startswith("https://commons.wikimedia.org/wiki/File:")
    assert (first["thumbnail_width"],first["thumbnail_height"],first["thumbnail_mime"])==(500,333,"image/jpeg")


def test_fallback_after_commons_rate_limit_keeps_flickr_source_and_license():
    def handler(req):
        if req.url.host=="commons.wikimedia.org":
            return httpx.Response(429)
        if req.url.path=="/v1/images/":
            assert req.url.params["category"]=="photograph" and req.url.params["mature"]=="false"
            return httpx.Response(200,json={"results":[openverse_photo()]})
        return jpeg()
    result=run(handler)
    assert result["provider"]=="Openverse"
    first,=result["photos"]
    assert first["license"]=="CC BY-SA 4.0" and first["author"]=="Photographer"
    assert first["source_url"]==openverse_photo()["foreign_landing_url"]
    assert first["thumbnail_mime"]=="image/jpeg"


def test_broken_mislabeled_and_untrusted_results_are_omitted():
    for invalid in (
        httpx.Response(200,headers={"Content-Type":"image/jpeg"},content=b"<html>denied"),
        httpx.Response(206,headers={"Content-Type":"text/html"},content=bytes.fromhex("ffd8ff")),
        httpx.Response(302,headers={"Location":"http://127.0.0.1/admin"}),
        httpx.Response(410),
    ):
        def handler(req):
            if req.url.host=="commons.wikimedia.org":
                return httpx.Response(200,json={"query":{"pages":[commons_page(1),
                    commons_page(2,thumburl="https://thumb.wikimedia.org@127.0.0.1/x"),
                    commons_page(3,mime="image/svg+xml"),commons_page(4,extmetadata={})]}})
            if req.url.host=="api.openverse.org":
                return httpx.Response(200,json={"results":[{**openverse_photo(),"mature":True}]})
            assert req.url.host=="thumb.wikimedia.org" and req.url.path.endswith("cat1.jpg")
            return invalid
        result=run(handler)
        assert result["photos"]==[] and result["reason"].startswith("No matching")


def test_blank_query_and_remote_failure_return_clean_results():
    assert not asyncio.run(photos.find_photo("   "))["photos"]
    def timeout(req):
        raise httpx.ReadTimeout("offline",request=req)
    result=run(timeout)
    assert result["photos"]==[] and result["reason"]=="Search providers unavailable"
