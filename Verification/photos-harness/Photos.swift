import Foundation
public enum PHAccessLevel:Equatable {case addOnly,readWrite}
public enum PHAuthorizationStatus:Equatable {case notDetermined,restricted,denied,authorized,limited}
public enum PHAssetCollectionType {case album}
public enum PHAssetCollectionSubtype {case albumRegular}
public enum PHAssetResourceType:Equatable {case photo,video}
public final class PHFetchOptions {}
public final class PHObjectPlaceholder:NSObject {public let localIdentifier:String;init(_ id:String){localIdentifier=id}}
public final class PHFetchResult<T> {let items:[T];init(_ items:[T]){self.items=items};public var count:Int{items.count};public func object(at index:Int)->T{items[index]}}
public final class PHAssetCollection:NSObject {
    public let localizedTitle:String?
    public var assets:[PHAsset]=[]
    public init(title:String){localizedTitle=title}
    public static func fetchAssetCollections(with type:PHAssetCollectionType,subtype:PHAssetCollectionSubtype,options:PHFetchOptions?)->PHFetchResult<PHAssetCollection>{
        PhotosMock.access {s in s.fetches+=1;return PHFetchResult(s.albums)}
    }
}
public final class PHAssetResourceCreationOptions {
    public init(){}
    public var shouldMoveFile=false
    public var uniformTypeIdentifier:String?
    public var originalFilename:String?
}
public struct Resource {
    public let type:PHAssetResourceType,file:URL?,data:Data?,move:Bool,name:String?,uti:String?
}
private final class Transaction {
    var albums:[PHAssetCollection]=[],resources:[Resource]=[],members=0,assets=0
}
public final class PhotoMockState {
    public var readWrite:PHAuthorizationStatus = .authorized,addOnly:PHAuthorizationStatus = .authorized,answer:PHAuthorizationStatus = .authorized
    public var prompts:[PHAccessLevel]=[],albums:[PHAssetCollection]=[],fetches=0,albumCreates=0,requests=0,assetRequests=0,members=0
    public var resources:[Resource]=[]
    public var hold=false,success=true,missingPlaceholder=false,rejectAlbumChange=false
    public var assetFetches=0,resourceRequests=0
    public var networkAllowed:[Bool]=[],cancelledResources:[Int32]=[]
    public var holdResources=false
    fileprivate var resourceCallbacks:[Int32:()->Void]=[:]
    fileprivate var resourceData:[Int32:(Data)->Void]=[:]
    public var heldResourceIDs:[Int32]{Array(resourceCallbacks.keys).sorted()}
    fileprivate var active:Transaction?,pending:[()->Void]=[]
    public var pendingCount:Int{pending.count}
}
public enum PhotosMock {
    private static let lock=NSRecursiveLock()
    private static var state=PhotoMockState()
    @discardableResult public static func access<T>(_ block:(PhotoMockState)->T)->T{lock.lock();defer{lock.unlock()};return block(state)}
    public static func reset(){lock.lock();defer{lock.unlock()};precondition(state.pending.isEmpty && state.resourceCallbacks.isEmpty);state=PhotoMockState()}
    public static func finish(){let call:(()->Void)?=access {s in s.pending.isEmpty ? nil : s.pending.removeFirst()};call?()}
    public static func deliverResource(_ id:Int32){let call=access {s in s.resourceData[id]=nil;return s.resourceCallbacks.removeValue(forKey:id)};call?()}
    public static func resourceChunk(_ data:Data,id:Int32){let call=access {$0.resourceData[id]};call?(data)}
}
public final class PHAsset:NSObject {
    public let localIdentifier:String
    public var resources:[PHAssetResource]
    public init(id:String,resources:[PHAssetResource]){localIdentifier=id;self.resources=resources}
    public static func fetchAssets(in album:PHAssetCollection,options:PHFetchOptions?)->PHFetchResult<PHAsset>{
        PhotosMock.access {s in s.assetFetches+=1};return PHFetchResult(album.assets)
    }
}
public final class PHAssetResource:NSObject {
    public let type:PHAssetResourceType,originalFilename:String
    public let chunks:[Data]
    public let failure:Bool
    public init(type:PHAssetResourceType,name:String,chunks:[Data],failure:Bool=false){self.type=type;originalFilename=name;self.chunks=chunks;self.failure=failure}
    public static func assetResources(for asset:PHAsset)->[PHAssetResource]{asset.resources}
}
public typealias PHAssetResourceDataRequestID=Int32
public final class PHAssetResourceRequestOptions {
    public init(){}
    public var isNetworkAccessAllowed=false
}
public final class PHAssetResourceManager {
    private static let instance=PHAssetResourceManager()
    public static func `default`()->PHAssetResourceManager{instance}
    public func requestData(for resource:PHAssetResource,options:PHAssetResourceRequestOptions?,dataReceivedHandler:@escaping(Data)->Void,completionHandler:@escaping(Error?)->Void)->PHAssetResourceDataRequestID {
        let id=PhotosMock.access {s in s.resourceRequests+=1;s.networkAllowed.append(options?.isNetworkAccessAllowed ?? false);return Int32(s.resourceRequests)}
        let callback={for data in resource.chunks{dataReceivedHandler(data)};completionHandler(resource.failure ? NSError(domain:"mock-Photos",code:1) : nil)}
        let held=PhotosMock.access {s in if s.holdResources{s.resourceCallbacks[id]=callback;s.resourceData[id]=dataReceivedHandler};return s.holdResources}
        if !held{callback()};return id
    }
    public func cancelDataRequest(_ id:PHAssetResourceDataRequestID){PhotosMock.access {$0.cancelledResources.append(id)}}
}
public final class PHAssetCollectionChangeRequest {
    public init?(for album:PHAssetCollection){if PhotosMock.access({$0.rejectAlbumChange}){return nil}}
    private init(){}
    public static func creationRequestForAssetCollection(withTitle title:String)->PHAssetCollectionChangeRequest {
        PhotosMock.access {s in s.albumCreates+=1;s.active!.albums.append(PHAssetCollection(title:title))};return PHAssetCollectionChangeRequest()
    }
    public func addAssets(_ assets:NSArray){PhotosMock.access {s in s.active!.members+=assets.count}}
}
public final class PHAssetCreationRequest {
    public let placeholderForCreatedAsset:PHObjectPlaceholder?
    private init(){placeholderForCreatedAsset=PhotosMock.access {$0.missingPlaceholder ? nil : PHObjectPlaceholder(UUID().uuidString)}}
    public static func forAsset()->PHAssetCreationRequest {PhotosMock.access {s in s.assetRequests+=1;s.active!.assets+=1};return PHAssetCreationRequest()}
    public func addResource(with type:PHAssetResourceType,fileURL:URL,options:PHAssetResourceCreationOptions?){
        PhotosMock.access {s in s.active!.resources.append(Resource(type:type,file:fileURL,data:nil,move:options?.shouldMoveFile ?? false,name:options?.originalFilename,uti:options?.uniformTypeIdentifier))}
    }
    public func addResource(with type:PHAssetResourceType,data:Data,options:PHAssetResourceCreationOptions?){
        PhotosMock.access {s in s.active!.resources.append(Resource(type:type,file:nil,data:data,move:options?.shouldMoveFile ?? false,name:options?.originalFilename,uti:options?.uniformTypeIdentifier))}
    }
}
public final class PHPhotoLibrary {
    private static let instance=PHPhotoLibrary()
    public static func shared()->PHPhotoLibrary{instance}
    public static func authorizationStatus(for level:PHAccessLevel)->PHAuthorizationStatus{PhotosMock.access {level == .readWrite ? $0.readWrite : $0.addOnly}}
    public static func requestAuthorization(for level:PHAccessLevel) async ->PHAuthorizationStatus {
        PhotosMock.access {s in s.prompts.append(level);if level == .readWrite{s.readWrite=s.answer}else{s.addOnly=s.answer};return s.answer}
    }
    public func performChanges(_ changes:()->Void,completionHandler:@escaping(Bool,Error?)->Void){
        let transaction=Transaction()
        PhotosMock.access {s in s.requests+=1;s.active=transaction;changes();s.active=nil}
        let completion={
            let success=PhotosMock.access {s in
                if s.success {s.albums+=transaction.albums;s.resources+=transaction.resources;s.members+=transaction.members}
                return s.success
            }
            completionHandler(success,nil)
        }
        let hold=PhotosMock.access {s in if s.hold{s.pending.append(completion)};return s.hold}
        if !hold{completion()}
    }
}
