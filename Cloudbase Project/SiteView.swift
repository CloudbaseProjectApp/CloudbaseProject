import SwiftUI
import Combine

// Landscape two-column layout. Each column is built as one manually-stacked
// VStack (not a sequence of native List rows), so row spacing/height and row
// separators are entirely under our control instead of the List's own
// per-row minimum height and full-width separator — which is why previous
// attempts using listRowInsets/listRowSeparator per pair couldn't shrink row
// height further or keep separators out of the black gap between columns.
//
// Each column gets a single rounded-rect background spanning its whole
// height (one shared card per column per section), separated from the other
// column by a plain black gap. Row separators are drawn by us, scoped to a
// single column, inset from that column's edges, and only ever between two
// rows (never above the first or below the last).
private let landscapeColumnCornerRadius: CGFloat = 10
private let landscapeColumnBackgroundColor = Color(uiColor: .secondarySystemGroupedBackground)
private let landscapeColumnMargin: CGFloat = 16
private let landscapeColumnGap: CGFloat = 16
private let landscapeColumnInnerPadding: CGFloat = 10
private let landscapeRowVerticalPadding: CGFloat = 8
private let landscapeSeparatorColor = Color(uiColor: .separator)
private let landscapeSeparatorHeight: CGFloat = 0.5

private struct LandscapeTwoColumnList<RowContent: View>: View {
    let leftCount: Int
    let rightCount: Int
    let leftRow: (Int) -> RowContent
    let rightRow: (Int) -> RowContent

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            column(count: leftCount, row: leftRow)
            Rectangle()
                .fill(Color.black)
                .frame(width: landscapeColumnGap)
            column(count: rightCount, row: rightRow)
        }
        .padding(.horizontal, landscapeColumnMargin)
    }

    @ViewBuilder
    private func column(count: Int, row: @escaping (Int) -> RowContent) -> some View {
        VStack(spacing: 0) {
            ForEach(0..<count, id: \.self) { index in
                row(index)
                    .padding(.horizontal, landscapeColumnInnerPadding)
                if index < count - 1 {
                    Rectangle()
                        .fill(landscapeSeparatorColor)
                        .frame(height: landscapeSeparatorHeight)
                        .padding(.horizontal, landscapeColumnInnerPadding)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: landscapeColumnCornerRadius, style: .continuous)
                .fill(landscapeColumnBackgroundColor)
        )
    }
}

struct SiteSelection: Identifiable, Equatable {
    var id = UUID()
    var site: Site
    var favoriteName: String
}

struct SiteView: View {
    @EnvironmentObject var sunriseSunsetViewModel: SunriseSunsetViewModel
    @EnvironmentObject var weatherCodesViewModel: WeatherCodeViewModel
    @EnvironmentObject var siteViewModel: SiteViewModel
    @EnvironmentObject var stationLatestReadingViewModel: StationLatestReadingViewModel
    @EnvironmentObject var userSettingsViewModel: UserSettingsViewModel
    @EnvironmentObject var siteDailyForecastViewModel: SiteDailyForecastViewModel
    @EnvironmentObject var siteForecastViewModel: SiteForecastViewModel
    
    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedSite: SiteSelection?
    @State private var isActive = false
    @State private var isEditingFavorites = false
    @State private var editableFavorites: [UserFavoriteSite] = []
    
    private var favoriteSites: [UserFavoriteSite] {
        userSettingsViewModel.userFavoriteSites
            .filter { $0.appRegion == RegionManager.shared.activeAppRegion }
            .sorted { $0.sortSequence < $1.sortSequence }
    }
    
    var body: some View {
        GeometryReader { geometry in
            let isLandscape = geometry.size.width > geometry.size.height

            VStack {
                Text("Tap on a site for readings history and forecast")
                    .font(.caption)
                    .foregroundColor(infoFontColor)

                List {
                    // Show any favorites first
                    if !editableFavorites.isEmpty || isEditingFavorites {
                        FavoritesSection(
                            favorites: $editableFavorites,
                            isEditingFavorites: $isEditingFavorites,
                            siteViewModel: siteViewModel,
                            onSelect: openSiteDetail,
                            isLandscape: isLandscape
                        )
                    }

                    // Show standard sites
                    let groupedSites = Dictionary(grouping: siteViewModel.sites) { $0.area }
                    let sortedGroupedSites: [(String, [Site])] = siteViewModel.areaOrder.compactMap { areaName in
                        guard let sitesInArea = groupedSites[areaName] else { return nil }
                        return (areaName, sitesInArea)
                    }
                    ForEach(sortedGroupedSites, id: \.0) { pair in
                        let area = pair.0
                        let areaSites = pair.1

                        Section(header:
                            Text(area)
                                .font(.subheadline)
                                .foregroundColor(sectionHeaderColor)
                                .bold()
                        ) {
                            if isLandscape {
                                let pairs = pairedRows(areaSites)
                                let leftSites = pairs.map { $0.0 }
                                let rightSites = pairs.compactMap { $0.1 }
                                LandscapeTwoColumnList(
                                    leftCount: leftSites.count,
                                    rightCount: rightSites.count,
                                    leftRow: { index in
                                        SiteRow(site: leftSites[index], onSelect: openSiteDetail, isLandscape: true)
                                    },
                                    rightRow: { index in
                                        SiteRow(site: rightSites[index], onSelect: openSiteDetail, isLandscape: true)
                                    }
                                )
                                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                                .listRowBackground(Color.clear)
                                .listRowSeparator(.hidden)
                            } else {
                                ForEach(areaSites) { site in
                                    SiteRow(site: site, onSelect: openSiteDetail, isLandscape: false)
                                }
                            }
                        }
                    }
                    VStack (alignment: .leading) {
                        Text("Readings data aggregated by Synoptic")
                            .font(.caption)
                            .foregroundColor(infoFontColor)
                        Text("https://synopticdata.com")
                            .font(.caption)
                            .foregroundColor(infoFontColor)
                    }
                    .listRowBackground(attributionBackgroundColor)
                }
                .environment(\.defaultMinListRowHeight, isLandscape ? 1 : 32) // default is ~44
                .environment(\.editMode, .constant(isEditingFavorites ? .active : .inactive))
            }
        }

        .onAppear {
            isActive = true
            editableFavorites = favoriteSites
            startTimer()
            guard !siteViewModel.sites.isEmpty else { return }
            Task {
                await stationLatestReadingViewModel.getLatestReadingsData(sitesOnly: true)
            }
        }
        
        .onDisappear {
            isActive = false
            
            // Save reordered favorites back to user settings
            persistFavoriteReordering()
        }
        
        .sheet(
            item: $selectedSite,
            onDismiss: {
                guard !siteViewModel.sites.isEmpty else { return }
                // Skipping getLatestReadingsData - sites not yet loaded
                Task {
                    await stationLatestReadingViewModel.getLatestReadingsData(sitesOnly: true)
                }
            }
        ) { selection in
            SiteDetailView(site: selection.site, favoriteName: selection.favoriteName)
                .setSheetConfig()
        }
        
        .onChange(of: scenePhase) { oldValue, newValue in
            if newValue == .active {
                isActive = true
                startTimer()
                guard !siteViewModel.sites.isEmpty else {
                    // Skipping getLatestReadingsData - sites not yet loaded
                    return
                }
                Task {
                    await stationLatestReadingViewModel.getLatestReadingsData(sitesOnly: true)
                }
            } else {
                isActive = false
            }
            
        }
        
        .onChange(of: isEditingFavorites) { _, newValue in
            if newValue == false {
                persistFavoriteReordering()
            }
        }
        
        // Get external changes (e.g., adding/removing favorites from site detail sheet)
        .onChange(of: userSettingsViewModel.userFavoriteSites) { oldValue, newValue in
            editableFavorites = favoriteSites
        }
        
        .onChange(of: RegionManager.shared.activeAppRegion) { _, _ in
            editableFavorites = favoriteSites
        }
    }
    
    private func persistFavoriteReordering() {
        let currentRegion = RegionManager.shared.activeAppRegion
        var updatedFavorites = userSettingsViewModel.userFavoriteSites.filter { $0.appRegion != currentRegion }
        updatedFavorites.append(contentsOf: editableFavorites)
        userSettingsViewModel.userFavoriteSites = updatedFavorites
        userSettingsViewModel.saveToStorage()
    }
    
    private func pairedRows(_ sites: [Site]) -> [(Site, Site?)] {
        var result: [(Site, Site?)] = []
        var index = 0
        while index < sites.count {
            let first = sites[index]
            let second = index + 1 < sites.count ? sites[index + 1] : nil
            result.append((first, second))
            index += 2
        }
        return result
    }

    private func openSiteDetail(_ site: Site) {
        let matchedFavorite = editableFavorites.first {
            ($0.favoriteType == "site" && $0.favoriteID == site.siteName) ||
            ($0.favoriteType == "station" && $0.stationID == site.readingsStation)
        }

        let favoriteName = matchedFavorite?.favoriteName ?? site.siteName
        selectedSite = SiteSelection(site: site, favoriteName: favoriteName)
    }
    
    private func startTimer() {
        DispatchQueue.main.asyncAfter(deadline: .now() + readingsRefreshInterval) {
            if isActive {
                startTimer()
                guard !siteViewModel.sites.isEmpty else {
                    // Skipping getLatestReadingsData - sites not yet loaded
                    return
                }
                Task {
                    await stationLatestReadingViewModel.getLatestReadingsData(sitesOnly: true)
                }
            }
        }
    }
}

struct FavoritesSection: View {
    @Binding var favorites: [UserFavoriteSite]
    @Binding var isEditingFavorites: Bool
    @State private var renamingFavoriteID: String?

    let siteViewModel: SiteViewModel
    let onSelect: (Site) -> Void
    let isLandscape: Bool

    var body: some View {
        Section(
            header:
                HStack {
                    Text("Favorites")
                        .font(.subheadline)
                        .foregroundColor(sectionHeaderColor)
                        .bold()
                    Spacer()
                    Button {
                        isEditingFavorites.toggle()
                    } label: {
                        if isEditingFavorites {
                            Image(systemName: checkmarkImage)
                                .imageScale(.medium)
                                .foregroundStyle(toolbarActiveImageColor)
                        } else {
                            Image(systemName: sortImage)
                                .imageScale(.medium)
                                .foregroundStyle(toolbarImageColor)
                        }
                    }
                    .buttonStyle(BorderlessButtonStyle())
                }
        ) {
            // Two-column layout only applies while viewing (not reordering) in landscape,
            // since onMove needs one favorite per row to compute valid drag indices.
            if isLandscape && !isEditingFavorites {
                let pairs = pairedFavorites()
                let leftFavorites = pairs.map { $0.0 }
                let rightFavorites = pairs.compactMap { $0.1 }
                LandscapeTwoColumnList(
                    leftCount: leftFavorites.count,
                    rightCount: rightFavorites.count,
                    leftRow: { index in favoriteRowContent(leftFavorites[index]) },
                    rightRow: { index in favoriteRowContent(rightFavorites[index]) }
                )
                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            } else {
                ForEach(favorites, id: \.id) { favorite in
                    favoriteRowContent(favorite)
                }
                .onMove { from, to in
                    withTransaction(Transaction(animation: nil)) {
                        moveFavorite(from: from, to: to)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func favoriteRowContent(_ favorite: UserFavoriteSite) -> some View {
        let binding = bindingForFavorite(favorite)
        if let (site, displayName) = siteFromFavorite(favorite) {
            FavoriteRow(
                favorite: binding,
                site: site,
                displayName: displayName,
                onSelect: onSelect,
                isLandscape: isLandscape,
                renamingFavoriteID: $renamingFavoriteID,
                myID: favorite.id
            )
        } else {
            EmptyView()
        }
    }

    private func pairedFavorites() -> [(UserFavoriteSite, UserFavoriteSite?)] {
        var result: [(UserFavoriteSite, UserFavoriteSite?)] = []
        var index = 0
        while index < favorites.count {
            let first = favorites[index]
            let second = index + 1 < favorites.count ? favorites[index + 1] : nil
            result.append((first, second))
            index += 2
        }
        return result
    }

    private func siteFromFavorite(_ fav: UserFavoriteSite) -> (Site, String)? {
        let display = fav.favoriteName.isEmpty ? fav.favoriteID : fav.favoriteName
        switch fav.favoriteType {
        case "site":
            if let match = siteViewModel.sites.first(where: { $0.siteName == fav.favoriteID }) {
                return (match, display)
            }
        case "station":
            let windDirection = SiteWindDirection( N:  "", NE: "", E:  "", SE: "", S:  "", SW: "", W:  "", NW: "" )
            
            return (Site(
                id:                 "favorite-\(fav.stationID)",
                area:               "Favorites",
                siteName:           fav.favoriteID,
                readingsNote:       "",
                forecastNote:       "",
                siteType:           "station",
                readingsAlt:        fav.readingsAlt,
                readingsSource:     fav.readingsSource,
                readingsStation:    fav.stationID,
                pressureZoneReadingTime: "",
                siteLat:            fav.siteLat,
                siteLon:            fav.siteLon,
                sheetRow:           0,
                windDirection:      windDirection
            ), display)
        default:
            return nil
        }
        return nil
    }

    private func bindingForFavorite(_ favorite: UserFavoriteSite) -> Binding<UserFavoriteSite> {
        guard let idx = favorites.firstIndex(where: { $0.id == favorite.id }) else {
            fatalError("Favorite not found")
        }
        return $favorites[idx]
    }

    private func moveFavorite(from source: IndexSet, to destination: Int) {
        // 1. Reorder the array in-place:
        favorites.move(fromOffsets: source, toOffset: destination)
        
        // 2. Update sortSequence to match the new order:
        for (newIndex, _) in favorites.enumerated() {
            favorites[newIndex].sortSequence = newIndex
        }
    }
}

struct SiteRow: View {
    @EnvironmentObject var stationLatestReadingViewModel: StationLatestReadingViewModel
    var site: Site
    var displayName: String? = nil
    var onSelect: (Site) -> Void
    var isLandscape: Bool = false

    var body: some View {
        Group {
            if isLandscape {
                rowContent
                    // Landscape rows are stacked in our own VStack (see
                    // LandscapeTwoColumnList), not native List rows, so this
                    // padding is what actually controls row height/spacing —
                    // listRowInsets below only applies to portrait's List rows.
                    .padding(.vertical, landscapeRowVerticalPadding)
            } else {
                rowContent
                    .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
            }
        }
    }

    private var rowContent: some View {
        VStack(alignment: .leading) {
            HStack {
                Text(displayName ?? site.siteName) // Use (favorite) display name if present
                    .font(.subheadline)
                    .foregroundColor(rowHeaderColor)
                if !isLandscape && site.readingsAlt != "" {
                    Text(formatAltitude(site.readingsAlt))
                        .font(.caption)
                        .foregroundColor(infoFontColor)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                Spacer()
                
                if stationLatestReadingViewModel.isLoading {
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle())
                        .scaleEffect(0.75)
                        .frame(width: 20, height: 20)
                }
                else if let latestReading = stationLatestReadingViewModel.latestSiteReadings.first (where: { $0.stationID == site.readingsStation }) {
                    if let windTime = latestReading.windTime {
                        // Split keeps hh:mm and strips the trailing "  %p" the JSON parser is creating
                        let windTimeParts = windTime.split(separator: " ", maxSplits: 1)
                        let windTimeText = windTimeParts.first.map(String.init) ?? windTime
                        Text(windTimeText)
                            .font(.caption)
                            .foregroundColor(infoFontColor)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    
                    if let windSpeed = latestReading.windSpeed {
                        if windSpeed == 0 {
                            Text("calm")
                                .font(.subheadline)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        } else {
                            Text(String(Int(windSpeed.rounded())))
                                .font(.subheadline)
                                .foregroundColor(windSpeedColor(windSpeed: Int(windSpeed.rounded()), siteType: site.siteType))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    } else {
                        Text ("Station down")
                            .font(.caption)
                            .foregroundColor(infoFontColor)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    
                    if let windGust = latestReading.windGust {
                        if windGust > 0 {
                            HStack {
                                Text("g")
                                    .font(.subheadline)
                                    .foregroundColor(infoFontColor)
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                Text(String(Int(windGust.rounded())))
                                    .font(.subheadline)
                                    .foregroundColor(windSpeedColor(windSpeed: Int(windGust.rounded()), siteType: site.siteType))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                        }
                    }
                    
                    if let windDirection = latestReading.windDirection {
                        Image(systemName: windArrow)
                            .rotationEffect(.degrees(windDirection - 180))
                            .font(.footnote)
                    }
                    
                } else {
                    Text ("Station down")
                        .font(.caption)
                        .foregroundColor(infoFontColor)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .contentShape(Rectangle()) // Makes entire area tappable
            .onTapGesture {
                onSelect(site)
            }
        }
    }
}

struct FavoriteRow: View {
    @EnvironmentObject var userSettingsViewModel: UserSettingsViewModel
    @Binding var favorite: UserFavoriteSite
    var site: Site?
    var displayName: String?
    var onSelect: (Site) -> Void
    var isLandscape: Bool = false

    @Binding var renamingFavoriteID: String?
    let myID: String

    @FocusState private var isTextFieldFocused: Bool
    private var isRenaming: Bool { renamingFavoriteID == myID }

    var body: some View {
        Group {
            if isRenaming {
                HStack {
                    TextField("Favorite Name", text: $favorite.favoriteName)
                        .textFieldStyle(RoundedBorderTextFieldStyle())
                        .font(.subheadline)
                        .focused($isTextFieldFocused)
                        .onSubmit { endRenaming() }
                    Spacer()
                }
                .padding(.vertical, 4)
            } else {
                if let site = site {
                    SiteRow(site: site, displayName: displayName, onSelect: onSelect, isLandscape: isLandscape)
                        .contextMenu {
                            Button("Rename") {
                                renamingFavoriteID = myID
                            }
                            .font(.caption)
                            .buttonStyle(BorderlessButtonStyle())
                        }
                        .onLongPressGesture {
                            renamingFavoriteID = myID
                        }
                } else {
                    EmptyView()
                }
            }
        }
        .onChange(of: isRenaming) {oldValue, newValue in
            if newValue {
                // small delay so the field is actually in the hierarchy
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    isTextFieldFocused = true
                }
            }
        }
    }

    private func endRenaming() {
        favorite.favoriteName = favorite.favoriteName.trimmingCharacters(in: .whitespacesAndNewlines)
        if favorite.favoriteName.isEmpty {
            favorite.favoriteName = ""
        }
        userSettingsViewModel.saveToStorage()
        renamingFavoriteID = nil
    }

}

// Extension to rename a Site without mutating the original
private extension Site {
    func renamed(to newName: String) -> Site {
        var copy = self
        copy.siteName = newName
        return copy
    }
}
