import Flutter
import GoogleMaps
import MapsIndoorsCore
import MapsIndoorsGoogleMaps

class FLNativeViewFactory: NSObject, FlutterPlatformViewFactory {
    private var messenger: FlutterBinaryMessenger
    private var mapsIndoorsData: MapsIndoorsData

    init(
        messenger: FlutterBinaryMessenger,
        mapsIndoorsData: MapsIndoorsData
    ) {
        self.messenger = messenger
        self.mapsIndoorsData = mapsIndoorsData
        super.init()
    }
    
    public func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
          return FlutterStandardMessageCodec.sharedInstance()
    }

    func create(
        withFrame frame: CGRect,
        viewIdentifier viewId: Int64,
        arguments args: Any?
    ) -> FlutterPlatformView {
        return FLNativeView(
            frame: frame,
            arguments: args,
            binaryMessenger: messenger,
            mapsIndoorsData: mapsIndoorsData)
    }
}

class FLNativeView: NSObject, FlutterPlatformView, MPMapControlDelegate, FlutterMapView {
    
    /// Nil when the app has no Google Maps API key, because creating a `GMSMapView` without one raises an exception that takes the whole app down.
    private var _GMSView: GMSMapView?
    /// What Flutter shows: the map, or an empty view when there is no map.
    private let rootView: UIView
    private var mapsIndoorsData: MapsIndoorsData
    private var mapConfig: MPMapConfigCodable?
    private var arguments: [String: Any]?
    private let googleApiKey = Bundle.main.object(forInfoDictionaryKey: "GoogleMapsAPIKey") as? String ?? ""
    
    init(
        frame: CGRect,
        arguments args: Any?,
        binaryMessenger messenger: FlutterBinaryMessenger?,
        mapsIndoorsData: MapsIndoorsData
    ) {
        arguments = args as? [String: Any]
        self.mapsIndoorsData = mapsIndoorsData;

        if let configArgs = arguments?["mapConfig"] as? String, let configData = configArgs.data(using: .utf8) {
            mapConfig = try? JSONDecoder().decode(MPMapConfigCodable.self, from: configData)
        }

        guard !googleApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            rootView = UIView(frame: frame)
            super.init()
            mapsIndoorsData.reportMapControlFailure(
                code: MPErrorCode.unknownError,
                message: "No Google Maps API key. Add it to the app's Info.plist under the key GoogleMapsAPIKey.")
            return
        }
        GMSServices.provideAPIKey(googleApiKey)

        let cameraPosition = if let initialCamPos = arguments?["initialCameraPosition"] as? String, let position = try? JSONDecoder().decode(CameraPosition.self, from: initialCamPos.data(using: .utf8)!) {
            Self.makeGMSCameraPosition(cameraPosition: position)
        } else {
            GMSCameraPosition()
        }

        let gmsView = GMSMapView(frame: frame, camera: cameraPosition)
        _GMSView = gmsView
        rootView = gmsView
        super.init()
        mapsIndoorsData.mapView = self
        
        if (MPMapsIndoors.shared.ready) {
            mapsIndoorsIsReady()
        } else {
            mapsIndoorsData.delegate.append(MIReadyDelegate(view: self))
        }
        
        // To fix an odd bug, where the map center would be in the top left corner of the view.
        // It should be the center of the view.
        gmsView.moveCamera(GMSCameraUpdate.setCamera(cameraPosition))
    }
    
    func view() -> UIView {
        return rootView
    }
    
    func mapsIndoorsIsReady() {
        guard mapsIndoorsData.mapView != nil, let gmsView = _GMSView else { return }

        DispatchQueue.main.async { [self] in
            let config = MPMapConfig(gmsMapView: gmsView, googleApiKey: googleApiKey)
            if let mapControl = MPMapsIndoors.createMapControl(mapConfig: config) {
                if let featureArgs = arguments?["features"] as? [Int] {
                    mapControl.hiddenFeatures = MPFeatureType.fixMapping(featureArgs)
                    mapControl.refresh()
                }
                mapControl.showUserPosition = mapConfig?.showUserPosition ?? false
                mapsIndoorsData.mapControl = mapControl
                mapsIndoorsData.directionsRenderer = nil
                mapsIndoorsData.mapControlMethodChannel?.invokeMethod("create", arguments: nil)
                mapControl.floorSelector = mapsIndoorsData.floorSelector
            } else {
                mapsIndoorsData.reportMapControlFailure(
                    code: MPErrorCode.unknownError,
                    message: "MapsIndoors could not create a map control for the Google map.")
            }
        }
    }
    
    func animateCamera(cameraUpdate: CameraUpdate, duration: Int) throws {
        guard let gmsView = _GMSView, let update = makeGMSCameraUpdate(cameraUpdate: cameraUpdate) else {
            throw MPError.unknownError
        }
        gmsView.animate(with: update)
    }
    
    func moveCamera(cameraUpdate: CameraUpdate) throws {
        guard let gmsView = _GMSView, let update = makeGMSCameraUpdate(cameraUpdate: cameraUpdate) else {
            throw MPError.unknownError
        }
        gmsView.moveCamera(update)
    }

    static func makeGMSCameraPosition(cameraPosition: CameraPosition) -> GMSCameraPosition {
        GMSCameraPosition(latitude: CLLocationDegrees(cameraPosition.target.latitude),
                          longitude: CLLocationDegrees(cameraPosition.target.longitude),
                          zoom: cameraPosition.zoom,
                          bearing: CLLocationDirection(floatLiteral: Double(cameraPosition.bearing)),
                          viewingAngle: Double(cameraPosition.tilt))
    }
    
    func makeGMSCameraUpdate(cameraUpdate: CameraUpdate) -> GMSCameraUpdate? {
        let update: GMSCameraUpdate
        
        switch cameraUpdate.mode {
        case "fromPoint":
            guard let point = cameraUpdate.point else {
                return nil
            }
            update = GMSCameraUpdate.setTarget(point.coordinate)
        case "fromBounds":
            guard let bounds = cameraUpdate.bounds else {
                return nil
            }
            update = GMSCameraUpdate.fit(GMSCoordinateBounds(coordinate: bounds.northEast, coordinate: bounds.southWest), withPadding: CGFloat(integerLiteral: cameraUpdate.padding!))
        case "zoomBy":
            update = (GMSCameraUpdate.zoom(by: cameraUpdate.zoom!))
        case "zoomTo":
            update = (GMSCameraUpdate.zoom(to: cameraUpdate.zoom!))
        case "fromCameraPosition":
            guard let position = cameraUpdate.position else {
                return nil
            }
            update = (GMSCameraUpdate.setCamera(GMSCameraPosition(latitude: CLLocationDegrees(position.target.latitude), longitude: CLLocationDegrees(position.target.longitude), zoom: position.zoom, bearing: CLLocationDirection(floatLiteral: Double(position.bearing)), viewingAngle: Double(position.tilt)) ))
        default:
            return nil
        }
        
        return update
    }
    
    func showCompassOnRotate(_ show: Bool) throws {
        guard let gmsView = _GMSView else {
            throw MPError.unknownError
        }
        gmsView.settings.compassButton = show
    }
}

class MIReadyDelegate: MapsIndoorsReadyDelegate {
    let view: FLNativeView
    
    init(view: FLNativeView) {
        self.view = view
    }
    
    func isReady(error: MPError?) {
        if (error == MPError.invalidApiKey || error == MPError.networkError || error == MPError.unknownError ) {
            //TODO: Do nothing i guees?
        }else {
            view.mapsIndoorsIsReady()
        }
    }
}

private class MPMapConfigCodable: Codable {
    var mapsindoorsTransitionLevel: Int?
    var textSize: Int?
    var showFloorSelector: Bool?
    var showInfoWindowOnLocationClicked: Bool?
    var showUserPosition: Bool?
    var useDefaultMapsIndoorsStyle: Bool?
}

extension MPFeatureType {
    static func fixMapping(_ features: [Int]) -> [Int] {
        features.compactMap { feature in
            switch feature {
            case 0: MPFeatureType.model2D
            case 1: MPFeatureType.walls2D
            case 2: MPFeatureType.model3D
            case 3: MPFeatureType.walls3D
            case 4: MPFeatureType.extrusion3D
            case 5: MPFeatureType.extrudedBuildings
            default: nil
            }
        }.map(\.rawValue)
    }
    
    static func fixMapping(_ features: [MPFeatureType]) -> [Int] {
        features.compactMap { feature in
            switch feature {
            case .model2D: 0
            case .walls2D: 1
            case .model3D: 2
            case .walls3D: 3
            case .extrusion3D: 4
            case .extrudedBuildings: 5
            default: nil
            }
        }
    }
}
