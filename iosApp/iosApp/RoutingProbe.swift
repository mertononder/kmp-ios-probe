import Foundation
import Shared
import Valhalla

/// Checks of the routing package that need a Mac. Each launch runs one mode and leaves a JSON report in Documents:
///   routing          template, route, trace, error shapes, timing
///   routing-demand   tiles over HTTP from a server on the same machine
///   routing-config   which blocks of the config the engine needs (a missing one may crash, so it runs alone)
///   routing-memory   ten routes with one cache size (`-probeCacheMb`, `-probeSet`), one process per size
final class RoutingProbe: NSObject, NativeProbeRunner {
    private let factory: RoutingFactory
    private let defaults = UserDefaults.standard
    private let files = FileManager.default
    private let documents = NSSearchPathForDirectoriesInDomains(.documentDirectory, .userDomainMask, true)[0]
    private let reportLock = NSLock()
    private var report: [String: Any] = [:]
    private var failures: [String] = []
    private var passes = 0
    private var section = "start"

    init(factory: RoutingFactory) {
        self.factory = factory
        super.init()
    }

    // MARK: report

    private var reportName: String { defaults.string(forKey: "probeReport") ?? "routing" }

    private func put(_ key: String, _ value: Any) {
        reportLock.lock()
        var part = report[section] as? [String: Any] ?? [:]
        part[key] = value
        report[section] = part
        reportLock.unlock()
        save()
    }

    private func expect(_ key: String, _ pass: Bool, _ value: Any) {
        reportLock.lock()
        if pass { passes += 1 } else { failures.append("\(section).\(key)") }
        reportLock.unlock()
        NSLog("PROBE %@ %@.%@", pass ? "PASS" : "FAIL", section, key)
        put(key, value)
    }

    private func save() {
        reportLock.lock()
        report["failures"] = failures
        report["passes"] = passes
        let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        reportLock.unlock()
        try? data?.write(to: URL(fileURLWithPath: "\(documents)/\(reportName).json"))
    }

    func note(key: String, value: String) { section = "kotlin"; put(key, value) }

    func check(key: String, pass: Bool, detail: String) { section = "kotlin"; expect(key, pass, detail) }

    func threadStackBytes() -> Int64 { Int64(pthread_get_stacksize_np(pthread_self())) }

    func finish() {
        save()
        try? Data("done".utf8).write(to: URL(fileURLWithPath: "\(documents)/\(reportName).done"))
    }

    func run(mode: String) {
        section = "environment"
        put("mode", mode)
        put("swift_caller_stack_bytes", threadStackBytes())
        put("main_thread", Thread.isMainThread)
        put("os", ProcessInfo.processInfo.operatingSystemVersionString)
        put("physical_memory_mb", ProcessInfo.processInfo.physicalMemory / 1_048_576)
        switch mode {
        case "routing":
            startTimes()
            template()
            routes()
            errors()
            timing()
        case "routing-demand": onDemand()
        case "routing-config": configBlocks()
        case "routing-memory": memory()
        default: expect("known_mode", false, mode)
        }
    }

    // MARK: config and requests

    private var andorraTar: String { "\(documents)/andorra/valhalla_tiles.tar" }
    private var andorraDir: String { "\(documents)/andorra/valhalla_tiles" }
    private var regionDir: String { "\(documents)/region" }

    private func templateObject() -> [String: Any] {
        let path = Bundle.main.resourcePath! + "/assets/valhalla/probe-config.json"
        let data = files.contents(atPath: path)!
        var object = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
        var mjolnir = object["mjolnir"] as! [String: Any]
        mjolnir["tile_dir"] = nil
        object["mjolnir"] = mjolnir
        return object
    }

    private func set(_ object: inout [String: Any], _ block: String, _ key: String, _ value: Any?) {
        var part = object[block] as? [String: Any] ?? [:]
        part[key] = value
        object[block] = part
    }

    private func write(_ object: [String: Any], _ name: String) -> String {
        let path = "\(documents)/config-\(name).json"
        // Valhalla's parser gets plain slashes, as a hand-written config would have.
        let data = try! JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes, .sortedKeys])
        try! data.write(to: URL(fileURLWithPath: path))
        return path
    }

    private func tarConfig(_ name: String, cacheMb: Int = 192) -> String {
        var object = templateObject()
        set(&object, "mjolnir", "tile_extract", andorraTar)
        set(&object, "mjolnir", "max_cache_size", cacheMb * 1_000_000)
        return write(object, name)
    }

    private func dirConfig(_ name: String, _ dir: String, cacheMb: Int = 192) -> String {
        var object = templateObject()
        set(&object, "mjolnir", "tile_dir", dir)
        set(&object, "mjolnir", "max_cache_size", cacheMb * 1_000_000)
        return write(object, name)
    }

    private func request(_ points: [(Double, Double)], costing: String = "motorcycle", extra: [String: Any] = [:]) -> String {
        var object: [String: Any] = [
            "locations": points.map { ["lat": $0.0, "lon": $0.1] },
            "costing": costing,
            "units": "kilometers",
        ]
        for (key, value) in extra { object[key] = value }
        return String(data: try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), encoding: .utf8)!
    }

    private let town = (42.5063, 1.5218)
    private let valley = (42.5676, 1.5976)
    private let pass = (42.5425, 1.7333)
    private let south = (42.4640, 1.4913)

    func kotlinConfigPath() -> String { tarConfig("kotlin") }

    func kotlinRequest() -> String { request([town, valley]) }

    // MARK: calls

    private func milliseconds(_ work: () -> Void) -> Double {
        let start = DispatchTime.now().uptimeNanoseconds
        work()
        return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    }

    private func describe(_ error: Error) -> [String: Any] {
        let parts = RoutingErrorParts(error)
        let ns = error as NSError
        return [
            "ok": false, "shape": parts.shape, "code": Int(parts.code), "message": parts.message,
            "localized": error.localizedDescription, "nserror": "\(ns.domain) \(ns.code)",
        ]
    }

    private func open(_ configPath: String) -> (Valhalla?, [String: Any]) {
        var engine: Valhalla?
        var info: [String: Any] = ["ok": true]
        let ms = milliseconds {
            do { engine = try Valhalla(configPath: configPath) } catch { info = describe(error) }
        }
        info["ms"] = ms
        return (engine, info)
    }

    private func json(_ text: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
    }

    private func routeSummary(_ text: String) -> [String: Any] {
        let object = json(text)
        guard let trip = object["trip"] as? [String: Any] else {
            return ["ok": true, "bytes": text.utf8.count, "top_keys": object.keys.sorted(), "head": String(text.prefix(120))]
        }
        let summary = trip["summary"] as? [String: Any] ?? [:]
        let legs = trip["legs"] as? [[String: Any]] ?? []
        return [
            "ok": true, "bytes": text.utf8.count,
            "top_keys": object.keys.sorted(),
            "trip_keys": trip.keys.sorted(),
            "leg_keys": (legs.first ?? [:]).keys.sorted(),
            "km": summary["length"] as? Double ?? -1, "seconds": summary["time"] as? Double ?? -1,
            "legs": legs.count,
            "maneuvers": legs.reduce(0) { $0 + (($1["maneuvers"] as? [Any])?.count ?? 0) },
            "status": trip["status"] as? Int ?? -1, "status_message": trip["status_message"] as? String ?? "",
            "alternates": (object["alternates"] as? [Any])?.count ?? 0,
        ]
    }

    private func raw(_ work: () throws -> String) -> (String?, [String: Any]) {
        call({ ["ok": true, "bytes": $0.utf8.count, "head": String($0.prefix(80))] }, work)
    }

    private func call(_ summary: (String) -> [String: Any], _ work: () throws -> String) -> (String?, [String: Any]) {
        var text: String?
        var info: [String: Any] = [:]
        let ms = milliseconds {
            do { text = try work() } catch { info = describe(error) }
        }
        if let text { info = summary(text) }
        info["ms"] = ms
        return (text, info)
    }

    private func route(_ engine: Valhalla?, _ request: String) -> (String?, [String: Any]) {
        guard let engine else { return (nil, ["ok": false, "shape": "engine not open"]) }
        return call(routeSummary) { try engine.route(rawRequest: request) }
    }

    private func isOk(_ info: [String: Any]) -> Bool { info["ok"] as? Bool == true }

    // MARK: start times (tzdata is unpacked by every init)

    private func startTimes() {
        section = "init"
        let tz = NSSearchPathForDirectoriesInDomains(.libraryDirectory, .userDomainMask, true)[0] + "/tzdata"
        put("tzdata_existed_before", files.fileExists(atPath: tz))
        let before = footprint()
        let path = tarConfig("init")
        var engines: [Valhalla] = []
        var times: [Double] = []
        for _ in 0..<6 {
            let (engine, info) = open(path)
            times.append(info["ms"] as? Double ?? -1)
            if let engine { engines.append(engine) }
        }
        expect("six_engines_open_at_once", engines.count == 6, engines.count)
        put("init_ms", times)
        put("footprint_mb_before_after_six_engines", [before, footprint()])
        engines.forEach { $0.close() }
        engines = []
        put("footprint_mb_after_close", footprint())
        // A missing config fails right after tzdata was unpacked, so this is close to the cost of tzdata alone.
        var tzTimes: [Double] = []
        for _ in 0..<5 { tzTimes.append(open("/nonexistent/config.json").1["ms"] as? Double ?? -1) }
        put("init_until_missing_config_ms", tzTimes)
        var count = 0
        var bytes = 0
        if let walker = files.enumerator(atPath: tz) {
            for case let name as String in walker {
                let attributes = try? files.attributesOfItem(atPath: tz + "/" + name)
                if attributes?[.type] as? FileAttributeType == .typeRegular {
                    count += 1
                    bytes += (attributes?[.size] as? Int) ?? 0
                }
            }
        }
        expect("tzdata_unpacked", count > 10, ["files": count, "bytes": bytes])
        let resource = Bundle.main.url(forResource: "ValhallaMobile_Valhalla", withExtension: "bundle")
        expect("resource_bundle_in_app", resource != nil, resource?.lastPathComponent ?? "missing")
    }

    // MARK: (a) template

    private func template() {
        section = "a_template"
        let (tar, tarOpen) = open(tarConfig("trimmed-tar"))
        expect("trimmed_tar_open", isOk(tarOpen), tarOpen)
        let tarRoute = route(tar, request([town, valley])).1
        expect("trimmed_tar_route", isOk(tarRoute), tarRoute)
        tar?.close()

        let (dir, dirOpen) = open(dirConfig("trimmed-dir", andorraDir))
        expect("trimmed_dir_open", isOk(dirOpen), dirOpen)
        let dirRoute = route(dir, request([town, valley])).1
        expect("trimmed_dir_route", isOk(dirRoute), dirRoute)
        dir?.close()

        // Control: the package's own default file, with its placeholder paths, unchanged.
        if let bundle = Bundle.main.url(forResource: "ValhallaMobile_Valhalla", withExtension: "bundle"),
           let data = files.contents(atPath: bundle.appendingPathComponent("default.json").path),
           var full = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            let untouched = open(write(full, "package-default"))
            put("package_default_open", untouched.1)
            untouched.0?.close()
            set(&full, "mjolnir", "tile_extract", andorraTar)
            let (engine, info) = open(write(full, "package-default-tar"))
            put("package_default_tar_open", info)
            put("package_default_tar_route", route(engine, request([town, valley])).1)
            engine?.close()
        } else {
            put("package_default_open", "default.json not found in the resource bundle")
        }

        // Limits are read from the file: a one kilometre limit must reject the route.
        var limited = templateObject()
        set(&limited, "mjolnir", "tile_extract", andorraTar)
        var limits = limited["service_limits"] as! [String: Any]
        var motorcycle = limits["motorcycle"] as! [String: Any]
        motorcycle["max_distance"] = 1000
        limits["motorcycle"] = motorcycle
        limited["service_limits"] = limits
        let (short, _) = open(write(limited, "limit"))
        let limitRoute = route(short, request([town, valley])).1
        expect("limit_is_applied", limitRoute["code"] as? Int == 154, limitRoute)
        short?.close()
        motorcycle["max_distance"] = 1_500_000
        limits["motorcycle"] = motorcycle
        limited["service_limits"] = limits
        let (long, _) = open(write(limited, "limit-long"))
        let longRoute = route(long, request([town, valley])).1
        expect("integer_limit_1500000_accepted", isOk(longRoute), longRoute)
        long?.close()
    }

    // MARK: (b) route and trace_attributes

    private func routes() {
        section = "b_route"
        let (engine, info) = open(tarConfig("routes"))
        expect("open", isOk(info), info)
        guard let engine else { return }
        for costing in ["motorcycle", "bicycle", "pedestrian"] {
            let result = route(engine, request([town, valley], costing: costing)).1
            expect("route_\(costing)", isOk(result) && (result["km"] as? Double ?? 0) > 5, result)
        }
        let options: [String: Any] = ["costing_options": ["motorcycle": ["use_highways": 0.0, "use_tolls": 0.0, "use_trails": 0.0]]]
        let optioned = route(engine, request([south, pass], extra: options)).1
        expect("route_costing_options", isOk(optioned), optioned)
        let alternates = route(engine, request([south, pass], extra: ["alternates": 2])).1
        expect("route_alternates", isOk(alternates), alternates)
        let timed = route(engine, request([town, valley], extra: ["date_time": ["type": 1, "value": "2026-12-01T09:00"] as [String: Any]])).1
        put("route_date_time", timed)
        let turkish = route(engine, request([town, valley], extra: ["language": "tr-TR"]))
        let legs = (json(turkish.0 ?? "")["trip"] as? [String: Any])?["legs"] as? [[String: Any]]
        let first = (legs?.first?["maneuvers"] as? [[String: Any]])?.first?["instruction"] as? String
        expect("route_language_tr", isOk(turkish.1), ["first_instruction": first ?? ""])
        let through = route(engine, request([town, valley], extra: ["locations": [
            ["lat": south.0, "lon": south.1, "type": "break"] as [String: Any],
            ["lat": town.0, "lon": town.1, "type": "through"] as [String: Any],
            ["lat": pass.0, "lon": pass.1, "type": "break"] as [String: Any],
        ]]))
        expect("route_through_point", isOk(through.1) && through.1["legs"] as? Int == 1, through.1)

        section = "b_trace"
        let (text, _) = route(engine, request([south, pass]))
        let shape = ((json(text ?? "")["trip"] as? [String: Any])?["legs"] as? [[String: Any]])?.first?["shape"] as? String
        guard let shape else { expect("shape", false, "no shape"); return }
        let points = decode(shape)
        put("shape_points", points.count)
        let filter: [String: Any] = ["attributes": ["edge.speed_limit", "edge.speed", "edge.road_class", "edge.names",
                                                    "edge.length", "edge.begin_shape_index", "edge.end_shape_index",
                                                    "matched.point", "matched.type", "shape"], "action": "include"]
        func trace(_ name: String, _ body: [String: Any], mustWork: Bool) -> String? {
            let text = String(data: try! JSONSerialization.data(withJSONObject: body), encoding: .utf8)!
            let (answer, info) = call({ self.traceSummary($0) }) { try engine.traceAttributes(rawRequest: text) }
            if mustWork { expect(name, isOk(info) && (info["edges"] as? Int ?? 0) > 0, info) } else { put(name, info) }
            return answer
        }
        _ = trace("edge_walk", ["encoded_polyline": shape, "costing": "motorcycle", "shape_match": "edge_walk", "filters": filter], mustWork: true)
        _ = trace("walk_or_snap", ["encoded_polyline": shape, "costing": "motorcycle", "shape_match": "walk_or_snap", "filters": filter], mustWork: true)
        // A recorded ride does not lie on the road: shift every third point by a few metres.
        let ride = stride(from: 0, to: points.count, by: 3).map { index -> [String: Double] in
            let shift = index % 2 == 0 ? 0.00004 : -0.00004
            return ["lat": points[index].0 + shift, "lon": points[index].1 + shift]
        }
        put("ride_points", ride.count)
        _ = trace("map_snap_filtered", ["shape": ride, "costing": "motorcycle", "shape_match": "map_snap", "filters": filter], mustWork: true)
        let unfiltered = trace("map_snap_unfiltered", ["shape": ride, "costing": "motorcycle", "shape_match": "map_snap"], mustWork: true)
        put("map_snap_unfiltered_has_size_t_sentinel", unfiltered?.contains("18446744073709551615") ?? false)
        _ = trace("edge_walk_off_road", ["shape": Array(ride.prefix(40)), "costing": "motorcycle", "shape_match": "edge_walk"], mustWork: false)
        _ = trace("map_snap_in_the_sea", ["shape": [["lat": 40.0, "lon": 5.0], ["lat": 40.001, "lon": 5.001]], "costing": "motorcycle", "shape_match": "map_snap"], mustWork: false)
        // The sample the live speed limit would send: a few recent fixes.
        _ = trace("map_snap_five_points", ["shape": Array(ride.prefix(5)), "costing": "motorcycle", "shape_match": "map_snap", "filters": filter], mustWork: true)
        engine.close()
    }

    private func traceSummary(_ text: String) -> [String: Any] {
        let object = json(text)
        let edges = object["edges"] as? [[String: Any]] ?? []
        let limits = edges.compactMap { $0["speed_limit"] as? Int }
        return [
            "ok": true, "bytes": text.utf8.count, "top_keys": object.keys.sorted(), "edges": edges.count,
            "edge_keys": (edges.first ?? [:]).keys.sorted(),
            "edges_with_speed_limit": limits.count,
            "speed_limits": Array(Set(limits)).sorted(),
            "matched_points": (object["matched_points"] as? [Any])?.count ?? 0,
        ]
    }

    /// Encoded polyline with six digits.
    private func decode(_ shape: String) -> [(Double, Double)] {
        var result: [(Double, Double)] = []
        var lat = 0, lon = 0, value = 0, shift = 0
        var isLat = true
        for byte in shape.utf8 {
            let part = Int(byte) - 63
            value |= (part & 0x1f) << shift
            shift += 5
            if part >= 0x20 { continue }
            let delta = (value & 1) != 0 ? ~(value >> 1) : (value >> 1)
            value = 0
            shift = 0
            if isLat { lat += delta } else {
                lon += delta
                result.append((Double(lat) / 1e6, Double(lon) / 1e6))
            }
            isLat.toggle()
        }
        return result
    }

    // MARK: (d) error shapes

    private func errors() {
        section = "d_errors"
        func openOnly(_ name: String, _ path: String, fails: Bool) {
            let (engine, info) = open(path)
            expect(name, isOk(info) != fails, info)
            engine?.close()
        }
        openOnly("open_missing_file", "\(documents)/does-not-exist.json", fails: true)
        let broken = "\(documents)/broken.json"
        try? Data("{\"mjolnir\": ".utf8).write(to: URL(fileURLWithPath: broken))
        openOnly("open_broken_json", broken, fails: true)
        var without = templateObject()
        without["mjolnir"] = nil
        openOnly("open_without_mjolnir", write(without, "no-mjolnir"), fails: true)

        // No tile source at all, a missing tar, a damaged tar, an empty folder: recorded, whichever way they fail.
        let target = request([town, valley])
        func openAndRoute(_ name: String, _ path: String) {
            let (engine, info) = open(path)
            let answer = route(engine, target).1
            expect(name, !isOk(answer), ["open": info, "route": answer])
            engine?.close()
        }
        openAndRoute("no_tile_source", write(templateObject(), "no-source"))
        var missing = templateObject()
        set(&missing, "mjolnir", "tile_extract", "\(documents)/nothing.tar")
        openAndRoute("missing_tar", write(missing, "missing-tar"))
        let damagedPath = "\(documents)/damaged.tar"
        try? Data(repeating: 0x41, count: 4096).write(to: URL(fileURLWithPath: damagedPath))
        var damaged = templateObject()
        set(&damaged, "mjolnir", "tile_extract", damagedPath)
        openAndRoute("damaged_tar", write(damaged, "damaged-tar"))
        let empty = "\(documents)/empty-tiles"
        try? files.createDirectory(atPath: empty, withIntermediateDirectories: true)
        openAndRoute("empty_folder", dirConfig("empty", empty))
        openAndRoute("folder_does_not_exist", dirConfig("no-folder", "\(documents)/no-such-folder"))

        // A tar wins over a folder; a folder next to a missing tar is used.
        var both = templateObject()
        set(&both, "mjolnir", "tile_extract", "\(documents)/nothing.tar")
        set(&both, "mjolnir", "tile_dir", andorraDir)
        let (bothEngine, bothOpen) = open(write(both, "both"))
        put("missing_tar_but_folder", ["open": bothOpen, "route": route(bothEngine, target).1])
        bothEngine?.close()

        let (engine, _) = open(tarConfig("errors"))
        guard let engine else { expect("open", false, "engine did not open"); return }
        func fails(_ name: String, _ body: String, code: Int? = nil) {
            let info = route(engine, body).1
            expect(name, !isOk(info) && (code == nil || info["code"] as? Int == code), info)
        }
        fails("bad_json", "not json")
        fails("empty_string", "")
        fails("empty_object", "{}")
        fails("one_location", request([town]))
        fails("unknown_costing", request([town, valley], costing: "hovercraft"))
        fails("location_in_the_sea", request([town, (40.0, 5.0)]))
        fails("outside_the_tiles", request([(48.8566, 2.3522), (48.86, 2.36)]), code: 171)
        fails("too_far", request([town, (60.0, 25.0)]), code: 154)
        // A ring of thin polygons around the start closes every road out of the town.
        let (lat, lon) = town
        func box(_ a: Double, _ b: Double, _ c: Double, _ d: Double) -> [[Double]] {
            [[lon + b, lat + a], [lon + d, lat + a], [lon + d, lat + c], [lon + b, lat + c], [lon + b, lat + a]]
        }
        let ring = [box(-0.004, -0.005, -0.0039, 0.005), box(0.0039, -0.005, 0.004, 0.005),
                    box(-0.004, -0.005, 0.004, -0.0049), box(-0.004, 0.0049, 0.004, 0.005)]
        let ringed = route(engine, request([town, valley], extra: ["exclude_polygons": ring])).1
        expect("unroutable_ring", !isOk(ringed), ringed)
        let usual = route(engine, target)
        let usualShape = ((json(usual.0 ?? "")["trip"] as? [String: Any])?["legs"] as? [[String: Any]])?.first?["shape"] as? String
        let usualPoints = decode(usualShape ?? "")
        if usualPoints.count > 10 {
            let middle = usualPoints[usualPoints.count / 2]
            let detour = route(engine, request([town, valley], extra: ["exclude_locations": [["lat": middle.0, "lon": middle.1]]])).1
            expect("exclude_locations_changes_route", isOk(detour) && detour["km"] as? Double != usual.1["km"] as? Double, detour)
        }
        put("format_pbf", raw { try engine.route(rawRequest: self.request([town, valley], extra: ["format": "pbf"])) }.1)
        put("format_osrm", raw { try engine.route(rawRequest: self.request([town, valley], extra: ["format": "osrm"])) }.1)
        put("trace_bad_json", raw { try engine.traceAttributes(rawRequest: "not json") }.1)
        put("trace_empty_object", raw { try engine.traceAttributes(rawRequest: "{}") }.1)
        // The engine is still usable after all of that.
        let after = route(engine, target).1
        expect("usable_after_errors", isOk(after), after)
        engine.close()
        engine.close()
        let closed = route(engine, target).1
        expect("closed_route", closed["code"] as? Int == -2, closed)
        let closedTrace = raw { try engine.traceAttributes(rawRequest: "{}") }.1
        expect("closed_trace", closedTrace["code"] as? Int == -2, closedTrace)
    }

    // MARK: (e) ten routes from a background thread

    private func timing() {
        section = "e_timing"
        let (engine, _) = open(tarConfig("timing"))
        guard let engine else { expect("open", false, "engine did not open"); return }
        let body = request([south, pass])
        var times: [Double] = []
        var lengths = Set<Int>()
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            self.put("background_thread_stack_bytes", self.threadStackBytes())
            for _ in 0..<10 {
                let (text, info) = self.route(engine, body)
                times.append(info["ms"] as? Double ?? -1)
                lengths.insert(text?.utf8.count ?? -1)
            }
            done.signal()
        }
        thread.start()
        done.wait()
        expect("ten_routes_same_answer", lengths.count == 1 && (lengths.first ?? 0) > 500, ["ms": times, "bytes": Array(lengths)] as [String: Any])
        put("footprint_mb", footprint())
        engine.close()
        put("footprint_mb_after_close", footprint())
    }

    // MARK: config blocks

    private func configBlocks() {
        section = "a_blocks"
        let target = request([town, valley])
        let paths = [
            "logging", "additional_data", "httpd", "statsd", "loki", "thor", "odin", "meili", "service_limits",
            "loki/actions", "loki/service", "loki/service_defaults", "loki/use_connectivity",
            "thor/service", "thor/costmatrix", "thor/bidirectional_astar", "thor/unidirectional_astar",
            "odin/service", "odin/markup_formatter", "meili/service", "meili/grid", "meili/default", "meili/customizable",
            "service_limits/hierarchy_limits", "service_limits/status", "service_limits/skadi", "service_limits/trace",
            "service_limits/isochrone", "service_limits/multimodal", "service_limits/max_exclude_polygons_vertices",
            "service_limits/min_linear_cost_factor",
            "mjolnir/max_cache_size", "mjolnir/use_lru_mem_cache", "mjolnir/global_synchronized_cache",
            "mjolnir/max_concurrent_reader_users",
        ]
        for path in paths {
            put("trying", path)
            var object = templateObject()
            set(&object, "mjolnir", "tile_extract", andorraTar)
            let parts = path.split(separator: "/").map(String.init)
            let present: Bool
            if parts.count == 1 {
                present = object[parts[0]] != nil
                object[parts[0]] = nil
            } else {
                present = (object[parts[0]] as? [String: Any])?[parts[1]] != nil
                set(&object, parts[0], parts[1], nil)
            }
            let (engine, info) = open(write(object, "block"))
            let routed = route(engine, target).1
            var traced: [String: Any] = ["ok": false]
            if let engine {
                let body = "{\"shape\":[{\"lat\":42.5063,\"lon\":1.5218},{\"lat\":42.5070,\"lon\":1.5240}],\"costing\":\"motorcycle\",\"shape_match\":\"map_snap\"}"
                traced = raw { try engine.traceAttributes(rawRequest: body) }.1
            }
            engine?.close()
            func short(_ value: [String: Any]) -> String { isOk(value) ? "ok" : "\(value["shape"] ?? "?")" }
            put("without " + path, ["in_template": present, "open": short(info), "route": short(routed), "trace": short(traced)] as [String: Any])
        }
        put("trying", "finished")
        expect("finished", true, "every variant was tried without a crash")
    }

    // MARK: (c) tiles on demand

    private var server: String { defaults.string(forKey: "probeServer") ?? "http://127.0.0.1:8765" }

    private func control(_ path: String) -> String {
        let done = DispatchSemaphore(value: 0)
        var text = ""
        let task = URLSession(configuration: .ephemeral).dataTask(with: URL(string: "\(server)/ctl/\(path)")!) { data, _, error in
            text = data.flatMap { String(data: $0, encoding: .utf8) } ?? "error \(String(describing: error))"
            done.signal()
        }
        task.resume()
        done.wait()
        return text
    }

    private func fresh(_ name: String) -> String {
        let dir = "\(documents)/tiles-\(name)"
        try? files.removeItem(atPath: dir)
        try? files.createDirectory(atPath: dir, withIntermediateDirectories: true)
        return dir
    }

    private func urlConfig(_ name: String, kind: String, set source: String, dir: String, gz: Bool, connectivity: Bool = false) -> String {
        var object = templateObject()
        set(&object, "mjolnir", "tile_url", "\(server)/\(kind)/\(source)/{tilePath}")
        set(&object, "mjolnir", "tile_url_gz", gz)
        set(&object, "mjolnir", "tile_dir", dir)
        set(&object, "mjolnir", "max_cache_size", 192_000_000)
        set(&object, "loki", "use_connectivity", connectivity)
        return write(object, name)
    }

    private func stored(_ dir: String) -> [String: Any] {
        var names: [String] = []
        var magic = Set<String>()
        var bytes = 0
        var id = ""
        if let walker = files.enumerator(atPath: dir) {
            for case let name as String in walker where name.contains(".") {
                if name == "id.txt" {
                    id = (try? String(contentsOfFile: dir + "/" + name, encoding: .utf8)) ?? "?"
                    continue
                }
                let data = files.contents(atPath: dir + "/" + name) ?? Data()
                names.append(name)
                bytes += data.count
                magic.insert(data.prefix(2).map { String(format: "%02x", $0) }.joined())
            }
        }
        return ["count": names.count, "bytes": bytes, "first_two_bytes": magic.sorted(), "id_txt": id, "names": names.sorted().prefix(12).map { $0 }]
    }

    @discardableResult
    private func demand(_ name: String, kind: String, gz: Bool, dir: String? = nil, source: String = "andorra",
                        points: [(Double, Double)]? = nil, connectivity: Bool = false) -> [String: Any] {
        let folder = dir ?? fresh(name)
        _ = control("reset")
        let (engine, info) = open(urlConfig(name, kind: kind, set: source, dir: folder, gz: gz, connectivity: connectivity))
        let body = request(points ?? [town, valley])
        let first = route(engine, body).1
        let firstLog = json(control("log"))
        _ = control("reset")
        let second = route(engine, body).1
        let secondLog = json(control("log"))
        engine?.close()
        return ["open": info, "route": first, "server": firstLog, "route_again": second, "server_again": secondLog, "stored": stored(folder)]
    }

    private func routed(_ result: [String: Any], _ key: String = "route") -> Bool { isOk(result[key] as? [String: Any] ?? [:]) }

    private func magic(_ result: [String: Any]) -> [String] {
        (result["stored"] as? [String: Any])?["first_two_bytes"] as? [String] ?? []
    }

    private func requests(_ result: [String: Any], _ key: String) -> Int {
        (result[key] as? [String: Any])?["requests"] as? Int ?? -1
    }

    private func onDemand() {
        section = "c_on_demand"
        put("server_hello", control("up"))
        put("urlcache_default", ["memory_capacity": URLCache.shared.memoryCapacity, "disk_capacity": URLCache.shared.diskCapacity])
        func cacheUse() -> [String: Int] {
            ["memory": URLCache.shared.currentMemoryUsage, "disk": URLCache.shared.currentDiskUsage]
        }
        put("urlcache_before", cacheUse())

        let rawGz = demand("raw-gz", kind: "gz", gz: true)
        expect("raw_gzip_no_content_encoding", routed(rawGz) && magic(rawGz) == ["1f8b"], rawGz)
        let encoded = demand("gz-ce", kind: "gzce", gz: true)
        expect("gzip_with_content_encoding", routed(encoded) && magic(encoded) == ["1f8b"], encoded)
        let typed = demand("gz-type", kind: "gztype", gz: true)
        expect("gzip_content_type_application_gzip", routed(typed) && magic(typed) == ["1f8b"], typed)
        let plain = demand("plain", kind: "plain", gz: true)
        expect("plain_body", routed(plain) && magic(plain) == ["1f8b"], plain)
        let plainStored = demand("plain-nogz", kind: "plain", gz: false)
        expect("plain_body_gz_off", routed(plainStored) && !magic(plainStored).contains("1f8b"), plainStored)
        let inflated = demand("gz-nogz", kind: "gz", gz: false)
        expect("raw_gzip_gz_off_is_inflated", routed(inflated) && !magic(inflated).contains("1f8b"), inflated)
        put("urlcache_after_small_downloads", cacheUse())

        let connected = demand("connectivity-on", kind: "gz", gz: true, connectivity: true)
        put("use_connectivity_true", connected)

        // Bodies that are not a tile must not be stored.
        for kind in ["html", "trunc", "missing", "error"] {
            let result = demand("bad-\(kind)", kind: kind, gz: true)
            let count = (result["stored"] as? [String: Any])?["count"] as? Int ?? -1
            expect("bad_\(kind)", !routed(result) && count == 0, result)
        }
        // A redirect, and a server that answers later than the getter's ten seconds.
        let redirect = demand("redirect", kind: "redirect", gz: true)
        put("redirect", redirect)

        // A failed download is remembered by the engine; a new engine asks again.
        _ = control("down")
        let dir = fresh("recovery")
        let (engine, _) = open(urlConfig("recovery", kind: "gz", set: "andorra", dir: dir, gz: true))
        let whileDown = route(engine, request([town, valley])).1
        _ = control("up")
        let sameEngine = route(engine, request([town, valley])).1
        engine?.close()
        let (second, _) = open(urlConfig("recovery", kind: "gz", set: "andorra", dir: dir, gz: true))
        let newEngine = route(second, request([town, valley])).1
        expect("fails_while_down", !isOk(whileDown), whileDown)
        put("same_engine_after_recovery", sameEngine)
        expect("new_engine_after_recovery", isOk(newEngine), newEngine)
        // Close while the HTTP session is idle, then everything again from the folder alone.
        second?.close()
        _ = control("down")
        _ = control("reset")
        let (offline, _) = open(urlConfig("recovery", kind: "gz", set: "andorra", dir: dir, gz: true))
        let offlineRoute = route(offline, request([town, valley])).1
        expect("cached_folder_server_down", isOk(offlineRoute), ["route": offlineRoute, "server": json(control("log"))])
        offline?.close()
        // The same folder without any URL in the config.
        let (folderOnly, folderOpen) = open(dirConfig("folder-only", dir))
        expect("cached_folder_no_url_is_refused", folderOnly == nil, folderOpen)
        folderOnly?.close()
        // The engine writes the URL (and the build id) of the tiles to id.txt and refuses another URL for that folder.
        let (other, otherOpen) = open(urlConfig("other-url", kind: "gzce", set: "andorra", dir: dir, gz: true))
        expect("cached_folder_other_url_is_refused", other == nil, otherOpen)
        other?.close()
        let idPath = dir + "/id.txt"
        put("id_txt", (try? String(contentsOfFile: idPath, encoding: .utf8)) ?? "missing")
        try? files.moveItem(atPath: idPath, toPath: dir + "-id-aside.txt")
        let (noId, noIdOpen) = open(dirConfig("folder-without-id", dir))
        let noIdRoute = route(noId, request([town, valley])).1
        expect("cached_folder_without_id_txt_no_url", isOk(noIdRoute), ["open": noIdOpen, "route": noIdRoute])
        noId?.close()
        _ = control("up")
        _ = control("reset")
        let (newUrl, newUrlOpen) = open(urlConfig("folder-without-id-url", kind: "gz", set: "andorra", dir: dir, gz: true))
        let newUrlRoute = route(newUrl, request([town, valley])).1
        expect("cached_folder_without_id_txt_url", isOk(newUrlRoute),
               ["open": newUrlOpen, "route": newUrlRoute, "server": json(control("log")), "stored": stored(dir)])
        newUrl?.close()

        // A folder whose tiles belong to another build than the server: id.txt with a foreign build id.
        let mixed = fresh("mixed-build")
        try? Data("\(server)/gz/andorra/{tilePath}\n12345\n".utf8).write(to: URL(fileURLWithPath: mixed + "/id.txt"))
        let (mixedEngine, mixedOpen) = open(urlConfig("mixed", kind: "gz", set: "andorra", dir: mixed, gz: true))
        let mixedFirst = route(mixedEngine, request([town, valley])).1
        let mixedSecond = route(mixedEngine, request([town, valley])).1
        mixedEngine?.close()
        put("other_build_id", ["open": mixedOpen, "route": mixedFirst, "route_again": mixedSecond, "stored": stored(mixed)])

        // Does the shared URL cache answer for the server? Cacheable headers, fresh folder each time.
        section = "c_url_cache"
        let cached1 = demand("cache-1", kind: "gzcc", gz: true)
        let cached2 = demand("cache-2", kind: "gzcc", gz: true)
        put("cacheable_first_folder_requests", requests(cached1, "server"))
        put("cacheable_second_folder_requests", requests(cached2, "server"))
        put("use_after_cacheable", cacheUse())
        URLCache.shared.removeAllCachedResponses()
        URLCache.shared.diskCapacity = 0
        URLCache.shared.memoryCapacity = 0
        Thread.sleep(forTimeInterval: 1)
        put("use_after_capacity_zero", cacheUse())
        let off1 = demand("cache-off-1", kind: "gzcc", gz: true)
        let off2 = demand("cache-off-2", kind: "gzcc", gz: true)
        put("capacity_zero_first_folder_requests", requests(off1, "server"))
        put("capacity_zero_second_folder_requests", requests(off2, "server"))
        expect("capacity_zero_always_asks_server", routed(off1) && routed(off2) && requests(off2, "server") == requests(off1, "server")
               && requests(off1, "server") > 0, cacheUse())

        // A larger region, if the CI built one.
        section = "c_region"
        if control("sets").contains("region") {
            let region = demand("region", kind: "gz", gz: true, source: "region", points: [(45.5481, 13.7302), (46.6625, 16.1664)])
            expect("region_on_demand", routed(region), region)
        } else {
            put("region", "not built")
        }

        section = "c_slow"
        _ = control("reset")
        let slowDir = fresh("slow")
        let (slow, _) = open(urlConfig("slow", kind: "slow", set: "andorra", dir: slowDir, gz: true))
        let slowRoute = route(slow, request([town, valley])).1
        expect("slow_server_ends", !isOk(slowRoute), ["route": slowRoute, "server": json(control("log"))])
        slow?.close()
    }

    // MARK: (e) memory

    /// Physical footprint in MB: what the system counts against an app's memory limit.
    private func footprint() -> Double { vm().0 }

    private func vm() -> (Double, Double, Double) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return (-1, -1, -1) }
        let mb = 1_048_576.0
        return (Double(info.phys_footprint) / mb, Double(info.resident_size) / mb, Double(info.resident_size_peak) / mb)
    }

    private func memory() {
        section = "e_memory"
        let cacheMb = defaults.integer(forKey: "probeCacheMb")
        let source = defaults.string(forKey: "probeSet") ?? "andorra"
        let lru = defaults.bool(forKey: "probeLru")
        put("cache_mb", cacheMb)
        put("set", source)
        put("lru_hard_control", lru)
        let before = vm()
        var object = templateObject()
        if source == "andorra" {
            set(&object, "mjolnir", "tile_extract", andorraTar)
        } else {
            set(&object, "mjolnir", "tile_dir", regionDir)
        }
        set(&object, "mjolnir", "max_cache_size", cacheMb * 1_000_000)
        if lru {
            set(&object, "mjolnir", "use_lru_mem_cache", true)
            set(&object, "mjolnir", "lru_mem_cache_hard_control", true)
        }
        let (engine, info) = open(write(object, "memory"))
        put("open", info)
        guard let engine else { expect("open", false, info); return }
        let opened = vm()
        let sampler = FootprintSampler { self.footprint() }
        var rows: [[String: Any]] = []
        let pairs: [((Double, Double), (Double, Double))] = source == "andorra"
            ? (0..<10).map { _ in (south, pass) }
            : [((45.5481, 13.7302), (46.6625, 16.1664)), ((46.4845, 13.7857), (45.5711, 15.1889)),
               ((45.9560, 13.6484), (46.4199, 15.8700)), ((46.3380, 13.5523), (45.9033, 15.5911)),
               ((45.6430, 14.8633), (46.5547, 15.6459)), ((46.0024, 14.0275), (46.3592, 15.1103)),
               ((45.8042, 15.1689), (46.0569, 14.5058)), ((45.7749, 14.2137), (46.2397, 15.2677)),
               ((46.6625, 16.1664), (46.3380, 13.5523)), ((45.5481, 13.7302), (46.6625, 16.1664))]
        var good = 0
        // Avoiding motorways makes the search open far more tiles, as a scenic profile does.
        let options: [String: Any] = ["alternates": 2, "costing_options": ["motorcycle": ["use_highways": 0.0, "use_tolls": 0.0]]]
        for (from, to) in pairs {
            sampler.reset()
            let answer = route(engine, request([from, to], extra: options)).1
            if isOk(answer) { good += 1 }
            let now = vm()
            rows.append(["ms": answer["ms"] ?? -1, "km": answer["km"] ?? -1, "ok": isOk(answer), "error": answer["shape"] ?? "",
                         "footprint_mb": now.0, "resident_mb": now.1, "peak_footprint_mb": sampler.peak()])
        }
        sampler.stop()
        put("routes", rows)
        let end = vm()
        engine.close()
        Thread.sleep(forTimeInterval: 1)
        let closed = vm()
        expect("ten_routes", good == 10, good)
        put("footprint_mb", ["before": before.0, "opened": opened.0, "after_ten": end.0, "closed": closed.0])
        put("resident_mb", ["before": before.1, "opened": opened.1, "after_ten": end.1, "closed": closed.1, "peak": closed.2])
    }
}

/// Highest footprint between two resets, sampled every two milliseconds from its own thread.
private final class FootprintSampler {
    private let lock = NSLock()
    private var highest = 0.0
    private var running = true

    init(_ read: @escaping () -> Double) {
        let thread = Thread { [self] in
            while keepGoing() {
                let value = read()
                lock.lock()
                highest = max(highest, value)
                lock.unlock()
                usleep(2_000)
            }
        }
        thread.start()
    }

    private func keepGoing() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return running
    }

    func reset() {
        lock.lock()
        highest = 0
        lock.unlock()
    }

    func peak() -> Double {
        lock.lock()
        defer { lock.unlock() }
        return highest
    }

    func stop() {
        lock.lock()
        running = false
        lock.unlock()
    }
}
