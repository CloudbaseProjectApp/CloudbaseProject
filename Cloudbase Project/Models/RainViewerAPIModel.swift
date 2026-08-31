import SwiftUI
import MapKit
import Foundation

// RainViewer Overlay Model
struct RainViewerTileOverlay: Decodable, Identifiable {
    let id = UUID() // Generated locally, not from JSON
    let path: String
    let time: Int
    
    private enum CodingKeys: String, CodingKey {
        case path
        case time
    }
}

// RainViewer API Response
struct RainViewerAPIResponse: Decodable {
    let radar: Radar
    let satellite: Satellite
    
    struct Radar: Decodable {
        let past: [RainViewerTileOverlay]
        let nowcast: [RainViewerTileOverlay]
    }
    struct Satellite: Decodable {
        let infrared: [RainViewerTileOverlay]
    }
}

// Tile overlay that clamps requests beyond apiMaximumZ down to the nearest
// available zoom level, so the map keeps showing a (scaled/blocky) image
// instead of going blank past RainViewer's free-tier zoom limit.
//
// NOTE: this is deliberately NOT done via MKTileOverlay.maximumZ. Setting
// that property tells MapKit's own renderer "this overlay has no data past
// z", and MKTileOverlayRenderer clamps the requested tile z to it *before*
// ever calling url(forTilePath:) — so the overlay just stops being drawn
// past that zoom instead of falling back to a scaled tile. Keeping
// maximumZ at its (high) default keeps MapKit requesting real tile paths
// at deep zoom levels, and loadTile below does the clamping ourselves.
//
// Simply remapping the URL isn't enough either: every deeper-zoom tile
// inside one apiMaximumZ tile would then resolve to the *same* image URL,
// so MapKit would stretch the entire source tile into each small grid
// cell (the whole tile repeated across the screen) instead of a blown-up
// crop of it. So instead we fetch the apiMaximumZ tile image ourselves and
// crop out just the sub-region the deeper tile corresponds to.
final class ZoomClampedTileOverlay: MKTileOverlay {
    var apiMaximumZ: Int = 7

    override func loadTile(at path: MKTileOverlayPath, result: @escaping (Data?, Error?) -> Void) {
        guard path.z > apiMaximumZ else {
            super.loadTile(at: path, result: result)
            return
        }

        // Walk the tile pyramid back down to apiMaximumZ: each zoom level up
        // halves the tile's width/height, so shift x/y right by the delta.
        let zoomDelta = path.z - apiMaximumZ
        let subtilesPerAxis = 1 << zoomDelta
        let basePath = MKTileOverlayPath(
            x: path.x >> zoomDelta,
            y: path.y >> zoomDelta,
            z: apiMaximumZ,
            contentScaleFactor: path.contentScaleFactor
        )

        URLSession.shared.dataTask(with: url(forTilePath: basePath)) { data, _, error in
            guard let data, let image = UIImage(data: data) else {
                result(nil, error)
                return
            }
            let subX = path.x % subtilesPerAxis
            let subY = path.y % subtilesPerAxis
            let cropped = Self.crop(
                image: image,
                subX: subX,
                subY: subY,
                subtilesPerAxis: subtilesPerAxis,
                outputSize: self.tileSize,
                scale: path.contentScaleFactor
            )
            result(cropped, cropped == nil ? error : nil)
        }.resume()
    }

    // Crops the (subX, subY) cell out of a subtilesPerAxis x subtilesPerAxis
    // grid overlaid on `image`, then scales that crop up to `outputSize` —
    // this is what produces the "blocky" zoomed-in look past apiMaximumZ.
    private static func crop(image: UIImage, subX: Int, subY: Int, subtilesPerAxis: Int, outputSize: CGSize, scale: CGFloat) -> Data? {
        guard let cgImage = image.cgImage else { return nil }
        let cropWidth = max(1, CGFloat(cgImage.width) / CGFloat(subtilesPerAxis))
        let cropHeight = max(1, CGFloat(cgImage.height) / CGFloat(subtilesPerAxis))
        let cropRect = CGRect(
            x: CGFloat(subX) * cropWidth,
            y: CGFloat(subY) * cropHeight,
            width: cropWidth,
            height: cropHeight
        )
        guard let croppedCG = cgImage.cropping(to: cropRect) else { return nil }

        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: outputSize, format: format)
        let scaledImage = renderer.image { _ in
            UIImage(cgImage: croppedCG).draw(in: CGRect(origin: .zero, size: outputSize))
        }
        return scaledImage.pngData()
    }
}

// Provider
final class RainViewerOverlayProvider {
    static let shared = RainViewerOverlayProvider()
    private init() {}
    
    private let baseURL = "https://tilecache.rainviewer.com"
    
    func fetchLatestOverlay(infrared: Bool = false) async throws -> MKTileOverlay? {
        
        // Get the API URL
        guard let apiURL = URL(string: AppURLManager.shared.getAppURL(URLName: "rainviewerAPI")!) else {
            print("Error: rainviewerAPI URL not found in AppURLManager")
            return nil
        }

        let response: RainViewerAPIResponse = try await AppNetwork.shared.fetchJSONAsync(
            url: apiURL,
            type: RainViewerAPIResponse.self
        )
        
        let overlayData: RainViewerTileOverlay?
        if infrared {
            overlayData = response.satellite.infrared.last
        } else {
            overlayData = response.radar.past.last // safest complete radar frame
        }
        
        guard let data = overlayData else {
            print("[RainViewer] No \(infrared ? "infrared" : "radar") frames available.")
            return nil
        }
        
        var cacheURLString: String
        if infrared {
            guard let baseURL = AppURLManager.shared.getAppURL(URLName: "rainviewerInfraredTileAPI") else {
                print("Error: rainviewerInfraredTileAPI URL not found in AppURLManager")
                return nil
            }
            cacheURLString = updateURL(url: baseURL, parameter: "datapath", value: data.path)
        } else {
            guard let baseURL = AppURLManager.shared.getAppURL(URLName: "rainviewerRadarTileAPI") else {
                print("Error: rainviewerRadarTileAPI URL not found in AppURLManager")
                return nil
            }
            cacheURLString = updateURL(url: baseURL, parameter: "datapath", value: data.path)
        }
        guard URL(string: cacheURLString) != nil else {
            print("Error: Invalid rainviewer cache URL after adding parameters; URL: \(cacheURLString), datapath: \(data.path)")
            return nil
        }
        
        let overlay = ZoomClampedTileOverlay(urlTemplate: cacheURLString)
        overlay.canReplaceMapContent = false
        overlay.minimumZ = 0
        // Leave maximumZ at MapKit's default so it keeps requesting tiles
        // past zoom 7 (and thus keeps drawing the overlay); apiMaximumZ is
        // what actually caps the RainViewer request to the free-tier limit.
        overlay.apiMaximumZ = 7
        overlay.tileSize = CGSize(width: 256, height: 256)
        return overlay
    }
}

// ViewModel
@MainActor
final class RainViewerOverlayViewModel: ObservableObject {
    @Published var radarOverlay: MKTileOverlay?
    @Published var infraredOverlay: MKTileOverlay?
    @Published var isLoading = false
    @Published var errorMessage: String?
    
    func loadAllOverlays(showRadar: Bool, showInfrared: Bool) {
        Task {
            isLoading = true
            errorMessage = nil
            do {
                
                async let infraredTask: MKTileOverlay? = showInfrared
                    ? RainViewerOverlayProvider.shared.fetchLatestOverlay(infrared: true) : nil
                
                async let radarTask: MKTileOverlay? = showRadar
                    ? RainViewerOverlayProvider.shared.fetchLatestOverlay(infrared: false) : nil
                
                let (newRadar, newInfrared) = try await (radarTask, infraredTask)
                
                if let newInfrared = newInfrared {
                    if infraredOverlay?.urlTemplate != newInfrared.urlTemplate {
                        infraredOverlay = newInfrared
                    }
                }
                
                if let newRadar = newRadar {
                    if radarOverlay?.urlTemplate != newRadar.urlTemplate {
                        radarOverlay = newRadar
                    }
                }
                
            } catch {
                errorMessage = error.localizedDescription
            }
            isLoading = false
        }
    }
}
