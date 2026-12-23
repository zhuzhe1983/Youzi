import AppKit
import Foundation
import Testing
@testable import Rapid

@Suite("HTML document preparation")
struct YouziHTMLDocumentTests {
    @Test func knownImportsOnly() throws {
        for path in YouziHTMLDocument.imports {
            let html = try YouziHTMLDocument.prepare("<!doctype html>\n<script src='\(path)'></script>\n<p>OK</p>")
            #expect(html.contains("Permission is hereby granted"))
            #expect(!html.contains("script src"))
            #expect(html.components(separatedBy: "\n").count == 3)
            #expect(html.hasSuffix("</script>\n<p>OK</p>"))
        }
        let unchanged = """
        <!-- <script src="three.min.js"></script> -->
        <textarea><script src="three.min.js"></script></textarea>
        <script src="https://elsewhere.invalid/three.min.js"></script>
        <script src="https://cdn.jsdelivr.net/npm/three@0.150.0/build/three.min.js"></script>
        <script async src="three.min.js"></script>
        """
        #expect(try YouziHTMLDocument.prepare(unchanged) == unchanged)
        #expect(throws: YouziHTMLIssue.dependency) {
            try YouziHTMLDocument.prepare(String(repeating: "<script src='three.min.js'></script>", count: 2))
        }
    }

    @Test func goals() {
        let pelican = YouziHTMLIntent("给我写个鹈鹕蹬自行车的 three.js html 文件")
        #expect(pelican.requiresMotion && pelican.requiresCanvas && pelican.requiresThree && !pelican.sourceOnly)
        #expect(!YouziHTMLIntent("静态网页，不要动画").requiresMotion)
        #expect(YouziHTMLIntent("原样保存这段 HTML，不要运行").sourceOnly)
        #expect(YouziHTMLIntent("Save this HTML source only").sourceOnly)
        #expect(YouziHTMLIntent("Just save this HTML").sourceOnly)
        #expect(YouziHTMLIntent("请勿自动运行此文件").sourceOnly)
        #expect(YouziHTMLIntent("保存 HTML，别打开").sourceOnly)
        #expect(YouziHTMLIntent("Don't execute the page").sourceOnly)
        #expect(!YouziHTMLIntent("不要只保存，打开运行，检查结果").sourceOnly)
        #expect(!YouziHTMLIntent("Don't just save the file, run it too").sourceOnly)
    }
}

@MainActor
@Suite("Generated HTML in a real, disposable WebKit page", .serialized)
struct YouziHTMLBrowserTests {
    private func check(_ source: String, _ goal: String = "page") async throws -> YouziHTMLInspection {
        try await YouziHTMLBrowser.inspect(YouziHTMLDocument.prepare(source), intent: .init(goal))
    }

    @Test func realPixelsAndInput() async throws {
        let page = try await check("""
        <button style='font-size:50px' onclick="this.textContent='READY'">GO</button>
        """, "interactive page")
        #expect(page.review.status == .checked)
        #expect(page.review.responses == [.click])
        #expect(!page.review.motion)
        let bytes = try #require(page.thumbnail)
        #expect(bytes.count < 128_000 && NSImage(data: bytes) != nil)
    }

    @Test func eachRequestedInputNeedsItsOwnEvidence() async throws {
        let source = """
        <button onclick="this.textContent='Clicked'">Go</button>
        <canvas width="480" height="320"></canvas>
        <script>
        const c = document.querySelector('canvas'), g = c.getContext('2d');
        function mark(x) {g.fillRect(x,10,60,60)}
        mark(0);
        c.onpointermove = e => { if (e.buttons) mark(80) };
        c.onwheel = () => mark(160);
        window.onkeydown = e => {if (e.code === 'Space') mark(240)};
        </script>
        """
        let goal = "支持拖动、滚轮缩放和空格键"
        let ok = try await check(source, goal)
        #expect(ok.review.status == .checked)
        #expect(ok.review.responses == [.drag, .wheel, .space])
        #expect(!ok.review.deliveryMessage(chinese: true).contains("点击"))
        let partial = try await check(source, goal + "，方向键也能操作")
        #expect(partial.review.status == .repair && partial.review.issue == .interaction)
        #expect(partial.review.missingInputs == [.keyboard])
        #expect(partial.review.summary(chinese: true).contains("右方向键"))
    }

    @Test func renderedAnimation() async throws {
        let result = try await check("""
        <canvas id="a" width="480" height="320"></canvas>
        <script>
        let x=0, c=document.querySelector('canvas').getContext('2d');
        function draw(){c.clearRect(0,0,480,320); c.fillRect(x,50,50,50); x=(x+3)%420; requestAnimationFrame(draw)}
        draw()
        </script>
        """, "canvas animation")
        #expect(result.review.status == .checked)
        #expect(result.review.motion)
        #expect(result.review.responses.isEmpty)
        #expect(result.laterFrame != nil && result.laterFrame != result.thumbnail)
    }

    @Test func hiddenViewSamplesCSSAndWebAnimations() async throws {
        let slide = """
        <style>
        div {width:100px;height:100px;background:blue;animation:slide 2s infinite alternate linear}
        @keyframes slide {from{transform:translateX(0)}to{transform:translateX(340px)}}
        </style>
        """
        let moving = try await check(slide + "<div></div>", "CSS 动画")
        #expect(moving.review.status == .checked && moving.review.motion)
        let paused = try await check(slide + "<div style='animation-play-state:paused'></div>", "CSS 动画")
        #expect(paused.review.issue == .motion && !paused.review.motion)
        let scripted = try await check("""
        <div style="width:120px;height:90px;background:red"></div>
        <script>
        document.querySelector('div').animate([{transform:'translateX(0)'},{transform:'translateX(300px)'}],
            {duration:1500,iterations:Infinity})
        </script>
        """, "HTML animation")
        #expect(scripted.review.status == .checked && scripted.review.motion)
    }

    @Test func colorOnlyResponseNeedsAnActualClick() async throws {
        let style = """
        <style>
        button {font-size:32px;background:white;transition:background-color .4s ease-in-out}
        button.done {background:green}
        div {width:100px;height:100px;background:blue;animation:slide 2s infinite alternate linear}
        @keyframes slide {to{transform:translateX(300px)}}
        </style>
        """
        let click = try await check(style + #"<button onclick="this.classList.add('done')">颜色</button>"#,
                                    "点击按钮切换颜色")
        #expect(click.review.status == .checked && click.review.responses == [.click])
        #expect(!click.review.motion)
        let unrelated = try await check(style + "<div></div><button>颜色</button>", "动画，点击按钮切换颜色")
        #expect(unrelated.review.motion && unrelated.review.issue == .interaction)
        #expect(unrelated.review.missingInputs == [.click])
    }

    @Test func easedCameraNeedsTimeAfterInput() async throws {
        let result = try await check("""
        <canvas width="500" height="300"></canvas>
        <script>
        const c = document.querySelector('canvas'), g = c.getContext('2d');
        let x = 20, target = x, previous = 0;
        c.onpointermove = e => {if(e.buttons) target = 310};
        function draw(t) {
            const dt = Math.max(0, (t-previous)/1000); previous = t;
            x += (target-x) * (1-Math.exp(-14*dt));
            g.clearRect(0,0,500,300); g.fillRect(x,60,100,100);
            requestAnimationFrame(draw);
        }
        requestAnimationFrame(draw);
        </script>
        """, "拖动改变视角")
        #expect(!result.review.motion && result.review.responses == [.drag])
        #expect(result.review.status == .checked)
    }

    @Test func detectsBrokenPages() async throws {
        for (source, goal, issue) in [
            ("<style>body{background:orange}</style>", "page", YouziHTMLIssue.blank),
            ("<p>Canvas</p>", "canvas", .canvas),
            ("<p>Heading</p><canvas></canvas>", "canvas", .canvas),
            ("<p>OK</p><script>console.error('private value')</script>", "page", .javascript),
            ("<button onclick=\"console.error('private value')\">Run</button>", "page", .javascript),
            ("<p>Done</p>", "animation", .motion),
            ("<button>Button</button>", "interactive page", .interaction),
            ("<h1>OK</h1><script>missingVariable()</script>", "page", .reference),
            ("<h1>OK</h1><script>const = ;</script>", "page", .syntax),
            ("<h1>OK</h1><script>Promise.reject(1)</script>", "page", .promise),
            ("<h1>OK</h1><script>setTimeout(()=>{throw Error('private value')},300)</script>", "page", .javascript)
        ] {
            let result = try await check(source, goal)
            #expect(result.review.issue == issue, "expected \(issue), got \(String(describing: result.review.issue))")
            #expect(!String(describing: result.review.object).contains("private value"))
        }
    }

    @Test func missingScriptIsReportedWithoutNetwork() async throws {
        let probe = try #require(LocalRequestProbe())
        defer { probe.stop() }
        let result = try await check("<h1>OK</h1><script src='http://127.0.0.1:\(probe.port)/x'></script><script>missing()</script>")
        #expect(result.review.issue == .dependency)
        #expect(probe.requestCount == 0)
    }

    @Test func cancelledAndHungPages() async throws {
        let start = ContinuousClock.now
        let hung = "<script>while(true) {}</script>"
        let task = Task { try await self.check(hung) }
        try await Task.sleep(for: .milliseconds(125))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        let timeout = try await YouziHTMLBrowser.inspect(hung, intent: .init("page"), timeout: .milliseconds(750))
        #expect(timeout.review.issue == .timeout)
        #expect(start.duration(to: .now) < .seconds(5))
        #expect(try await check("<h1>Next page</h1>").review.status == .checked)
    }

    @Test func realThreeJS() async throws {
        let result = try await check("""
        <!doctype html><script src="three.min.js"></script><body><canvas width="100" height="30"></canvas>
        <script>
        document.querySelector('canvas').getContext('2d').fillRect(2,2,14,18);
        const renderer = new THREE.WebGLRenderer({antialias:true});
        renderer.setSize(800,480);
        document.body.appendChild(renderer.domElement);
        const scene = new THREE.Scene();
        const camera = new THREE.PerspectiveCamera(45,800/480,.1,100);
        camera.position.z=4;
        const cube=new THREE.Mesh(new THREE.BoxGeometry(1.5,1.5,1.5),new THREE.MeshNormalMaterial());
        scene.add(cube);
        function render(t){cube.rotation.y=t*.001;renderer.render(scene,camera);requestAnimationFrame(render)}
        render(0)
        </script>
        """, "Three.js animation")
        #expect(result.review.status == .checked)
        #expect(result.review.motion)
        #expect(result.review.responses.isEmpty)
    }
}
