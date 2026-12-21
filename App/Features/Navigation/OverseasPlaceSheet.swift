import SwiftUI
import CoreLocation
import FirebaseFunctions
import FirebaseAuth
import FirebaseAppCheck
import GoogleMaps
import TanosiCore

enum OverseasPlaceSelectionRole { case origin, destination }

struct OverseasPlaceSheet: View {
    let place: OverseasPlace
    let openURL: OpenURLAction
    let choose: (OverseasPlaceSelectionRole, Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var details: [String: Any]?
    @State private var loadedPhotos: [[String: Any]] = []
    @State private var error: String?
    @State private var tab: PlaceTab = .overview
    @State private var showHours = false
    @State private var photosLoaded = false

    private enum PlaceTab: String, CaseIterable, Identifiable {
        case overview = "개요", menu = "메뉴", reviews = "리뷰", photos = "사진", info = "정보"
        var id: String { rawValue }
    }

    var body: some View {
        VStack(spacing: 0) {
            Capsule().fill(Color(.systemGray4))
                .frame(width: 38, height: 5)
                .padding(.top, 8)
                .padding(.bottom, 14)
            HStack(spacing: 14) {
                Text(name).font(.title2.bold()).lineLimit(2)
                Spacer(minLength: 0)
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .frame(width: 36, height: 36)
                        .background(Color(.systemGray6), in: Circle())
                }
                .accessibilityLabel("장소 정보 닫기")
            }
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(.primary)
            .padding(.horizontal, 20)
            .padding(.bottom, 18)
            if tab == .overview, details != nil {
                placeSummary.padding(.horizontal, 20).padding(.bottom, 12)
            }
            actions.padding(.horizontal, 16).padding(.bottom, 14)
            tabs.padding(.horizontal, 20)
            Divider()
            ScrollView {
                if details == nil && error == nil {
                    skeleton.padding(20)
                } else {
                    VStack(alignment: .leading, spacing: 22) {
                        if tab == .overview {
                            if !overviewPhotoIndices.isEmpty { photoPreview }
                        }
                        tabContent
                        if let error { Text(error).font(.footnote).foregroundStyle(.secondary) }
                        Text("Powered by Google").font(.caption2).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
                }
            }
        }
        .background(.white)
        .modifier(FeatureGuideSheetSpotlight(route: .overseasNavigation, step: "route"))
        .task(id: place.id) {
            let photoCallable = Functions.functions(region: "asia-northeast3").httpsCallable("googleWalking")
            photoCallable.timeoutInterval = 15
            async let photoResult = photoCallable.call(["operation": "photos", "placeID": place.id])
            do {
                if details == nil {
                    let detailCallable = Functions.functions(region: "asia-northeast3").httpsCallable("googleWalking")
                    detailCallable.timeoutInterval = 12
                    let result = try await detailCallable.call(["operation": "details", "placeID": place.id])
                    if let fetched = result.data as? [String: Any] {
                        // Google's Places policy does not allow keeping addresses or reviews, so this is not cached.
                        details = fetched
                    }
                }
            } catch {
                self.error = "장소 상세 정보를 불러오지 못했어요."
            }
            do {
                let photos = try await photoResult
                loadedPhotos = (photos.data as? [String: Any])?["photoItems"] as? [[String: Any]] ?? []
            } catch {
                loadedPhotos = []
            }
            photosLoaded = true
        }
    }

    @ViewBuilder private var placeSummary: some View {
        VStack(alignment: .leading, spacing: 5) {
        if let rating = details?["rating"] as? Double {
            HStack(spacing: 6) {
                Text(String(format: "%.1f", rating)).font(.headline)
                Text("★★★★★").foregroundStyle(.orange)
                Text("(\(details?["userRatingCount"] as? Int ?? 0))").foregroundStyle(.secondary)
            }
        }
        if let category = (details?["primaryTypeDisplayName"] as? [String: Any])?["text"] as? String {
            Text(category).font(.subheadline).foregroundStyle(.secondary)
        }
        if let hours = details?["regularOpeningHours"] as? [String: Any],
           let open = hours["openNow"] as? Bool {
            Text(open ? "영업 중" : "영업 종료")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(open ? .green : .red)
        }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var name: String {
        (details?["displayName"] as? [String: Any])?["text"] as? String ?? place.name
    }

    private var photoItems: [[String: Any]] {
        loadedPhotos.filter { $0["uri"] as? String != nil }
    }

    private var overviewPhotoIndices: [Int] { Array(photoItems.indices.prefix(3)) }

    private var skeleton: some View {
        VStack(alignment: .leading, spacing: 12) {
            RoundedRectangle(cornerRadius: 7).fill(Color(.systemGray5)).frame(width: 180, height: 18)
            RoundedRectangle(cornerRadius: 7).fill(Color(.systemGray5)).frame(width: 250, height: 18)
            HStack {
                ForEach(0..<4) { _ in
                    Capsule().fill(Color(.systemGray5)).frame(height: 44)
                }
            }
            RoundedRectangle(cornerRadius: 16).fill(Color(.systemGray5)).frame(height: 180)
        }
        .accessibilityLabel("장소 정보를 불러오는 중")
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("경로를 눌러 도보 또는 대중교통을 선택하세요")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(TanosiTheme.muted)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    action("경로", icon: "arrow.triangle.turn.up.right.diamond.fill", primary: true) {
                        choose(.destination, true)
                        NotificationCenter.default.post(name: .featureGuideAction,
                            object: FeatureGuideTap(route: .overseasNavigation, step: "route"))
                    }
                    .modifier(FeatureGuideTarget(route: .overseasNavigation, shape: .rounded(22), step: "route"))
                    action("출발", icon: "location.north.fill") { choose(.origin, false) }
                    action("도착", icon: "mappin") { choose(.destination, false) }
                    if let phone = details?["nationalPhoneNumber"] as? String,
                       let url = URL(string: "tel:\(phone.filter { $0.isNumber || $0 == "+" })") {
                        action("전화", icon: "phone.fill") { openURL(url) }
                    }
                }
            }
        }
    }

    private func action(_ title: String, icon: String, primary: Bool = false, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 16)
                .frame(height: 44)
                .foregroundStyle(primary ? .white : Color(red: 0.02, green: 0.32, blue: 0.38))
                .background(primary ? Color(red: 0.02, green: 0.49, blue: 0.56) : Color(red: 0.82, green: 0.95, blue: 0.97), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func photoGallery(_ indices: [Int]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(indices, id: \.self) { index in
                    let item = photoItems[index]
                    if let uri = item["uri"] as? String, let url = URL(string: uri) {
                        VStack(alignment: .leading, spacing: 3) {
                            photoTile(url: url, height: 150)
                                .frame(width: 175, height: 150)
                            if let credit = item["credit"] as? String, !credit.isEmpty {
                                Text(credit).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                    .frame(width: 175, alignment: .leading)
                            }
                        }
                    }
                }
            }
        }
    }

    private func photoGrid(_ indices: [Int]) -> some View {
        LazyVGrid(columns: [.init(.flexible(), spacing: 8), .init(.flexible(), spacing: 8)], spacing: 8) {
            ForEach(indices, id: \.self) { index in
                if let uri = photoItems[index]["uri"] as? String, let url = URL(string: uri) {
                    photoTile(url: url, height: 180)
                        .frame(height: 180)
                        .accessibilityLabel("\(name) 사진 \(index + 1)")
                }
            }
        }
    }

    private var photoPreview: some View {
        VStack(alignment: .leading, spacing: 4) {
            if overviewPhotoIndices.count >= 3,
               let first = URL(string: photoItems[overviewPhotoIndices[0]]["uri"] as? String ?? ""),
               let second = URL(string: photoItems[overviewPhotoIndices[1]]["uri"] as? String ?? ""),
               let third = URL(string: photoItems[overviewPhotoIndices[2]]["uri"] as? String ?? "") {
                GeometryReader { geometry in
                    HStack(spacing: 8) {
                        photoTile(url: first, height: 260)
                            .frame(width: geometry.size.width * 0.59)
                        VStack(spacing: 8) {
                            photoTile(url: second, height: 126)
                            photoTile(url: third, height: 126)
                        }
                    }
                }
                .frame(height: 260)
            } else {
                photoGallery(overviewPhotoIndices)
            }
            let credits = overviewPhotoIndices.compactMap { photoItems[$0]["credit"] as? String }
                .filter { !$0.isEmpty }
            if !credits.isEmpty {
                Text("사진: " + credits.joined(separator: ", "))
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }

    private func photoTile(url: URL, height: CGFloat) -> some View {
        GeometryReader { geometry in
            AsyncImage(url: url) { image in
                image.resizable().scaledToFill()
                    .frame(width: geometry.size.width, height: height)
                    .clipped()
            } placeholder: {
                Color(.systemGray5)
                    .frame(width: geometry.size.width, height: height)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var tabs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 24) {
                ForEach(PlaceTab.allCases) { item in
                    Button { tab = item } label: {
                        VStack(spacing: 8) {
                            Text(item.rawValue).font(.subheadline.weight(tab == item ? .bold : .regular))
                            Capsule().fill(tab == item ? Color(red: 0.02, green: 0.49, blue: 0.56) : .clear).frame(height: 3)
                        }
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(tab == item ? Color(red: 0.02, green: 0.49, blue: 0.56) : .secondary)
                }
            }
        }
    }

    @ViewBuilder private var tabContent: some View {
        switch tab {
        case .overview:
            if let address = details?["formattedAddress"] as? String {
                Label(address, systemImage: "mappin.and.ellipse")
                    .font(.subheadline)
                    .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background(Color(.systemGray6), in: RoundedRectangle(cornerRadius: 14))
            }
            if let hours = (details?["regularOpeningHours"] as? [String: Any])?["weekdayDescriptions"] as? [String] {
                DisclosureGroup(isExpanded: $showHours) {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(hours, id: \.self) {
                            Text($0).font(.subheadline)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                } label: {
                    Label("영업시간", systemImage: "clock")
                        .font(.subheadline.weight(.semibold))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background(Color(.systemGray6), in: RoundedRectangle(cornerRadius: 14))
            }
            if let phone = details?["nationalPhoneNumber"] as? String {
                Label(phone, systemImage: "phone").font(.subheadline)
            }
            if let website = details?["websiteUri"] as? String, let url = URL(string: website) {
                Link(destination: url) { Label("웹사이트", systemImage: "globe") }
            }
        case .menu:
            Text("장소 사진에서 메뉴 확인").font(.headline)
            if !photosLoaded { ProgressView("사진을 불러오는 중") }
            else if photoItems.isEmpty { Text("제공된 사진이 없어요.").foregroundStyle(.secondary) }
            else { photoGallery(Array(photoItems.indices)) }
        case .reviews:
            if let rating = details?["rating"] as? Double {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(String(format: "%.1f", rating)).font(.largeTitle.bold())
                    VStack(alignment: .leading) {
                        Text("★★★★★").foregroundStyle(.orange)
                        Text("평가 \(details?["userRatingCount"] as? Int ?? 0)개")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            let reviews = details?["reviews"] as? [[String: Any]] ?? []
            if reviews.isEmpty { Text("표시할 리뷰가 없어요.").foregroundStyle(.secondary) }
            ForEach(reviews.indices, id: \.self) { index in
                let review = reviews[index]
                VStack(alignment: .leading, spacing: 8) {
                    Text((review["authorAttribution"] as? [String: Any])?["displayName"] as? String ?? "방문자")
                        .font(.subheadline.bold())
                    if let rating = review["rating"] as? Int {
                        Text(String(repeating: "★", count: max(0, min(rating, 5))))
                            .foregroundStyle(.orange)
                    }
                    if let time = review["relativePublishTimeDescription"] as? String {
                        Text(time).font(.caption).foregroundStyle(.secondary)
                    }
                    if let text = (review["text"] as? [String: Any])?["text"] as? String {
                        Text(text).font(.subheadline)
                    }
                }
                Divider()
            }
        case .photos:
            if !photosLoaded { ProgressView("사진을 불러오는 중") }
            else if photoItems.isEmpty { Text("사진이 없어요.").foregroundStyle(.secondary) }
            else {
                Text("전체 사진").font(.headline)
                photoGrid(Array(photoItems.indices))
                Text("사진 제공: Google Maps 및 장소 사진 제공자")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        case .info:
            if let website = details?["websiteUri"] as? String, let url = URL(string: website) {
                Link(destination: url) { Label("웹사이트", systemImage: "globe") }
            }
            if let address = details?["formattedAddress"] as? String {
                Label(address, systemImage: "mappin.and.ellipse")
            }
            infoOptions
        }
    }

    @ViewBuilder private var infoOptions: some View {
        let options: [(String, String)] = [
            ("dineIn", "매장 내 식사"), ("takeout", "포장"), ("delivery", "배달 서비스"),
            ("servesLunch", "점심 식사"), ("servesDinner", "저녁 식사"),
            ("servesVegetarianFood", "채식 메뉴")
        ]
        if options.contains(where: { details?[$0.0] as? Bool != nil }) {
            Text("서비스 옵션").font(.headline)
            ForEach(options, id: \.0) { option in
                if let available = details?[option.0] as? Bool {
                    Label(option.1, systemImage: available ? "checkmark" : "xmark")
                        .foregroundStyle(available ? .primary : .secondary)
                }
            }
        }
        if let access = details?["accessibilityOptions"] as? [String: Any], !access.isEmpty {
            Text("접근성").font(.headline)
            if let entrance = access["wheelchairAccessibleEntrance"] as? Bool {
                Label("휠체어 이용 가능 출입구", systemImage: entrance ? "checkmark" : "xmark")
            }
            if let parking = access["wheelchairAccessibleParking"] as? Bool {
                Label("휠체어 이용 가능 주차장", systemImage: parking ? "checkmark" : "xmark")
            }
            if let restroom = access["wheelchairAccessibleRestroom"] as? Bool {
                Label("휠체어 이용 가능 화장실", systemImage: restroom ? "checkmark" : "xmark")
            }
        }
    }

    private var googlePlaceURL: URL? {
        var url = URLComponents(string: "https://www.google.com/maps/search/")
        url?.queryItems = [
            URLQueryItem(name: "api", value: "1"),
            URLQueryItem(name: "query", value: "\(place.latitude),\(place.longitude)"),
            URLQueryItem(name: "query_place_id", value: place.id),
        ]
        return url?.url
    }
}
