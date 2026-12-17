import SwiftUI

struct AttributeFilterPanel: View {
    @EnvironmentObject private var appState: AppState

    private func binding<Value>(_ keyPath: WritableKeyPath<GalleryAttributeFilter, Value>) -> Binding<Value> {
        Binding(
            get: { appState.attributeFilter[keyPath: keyPath] },
            set: { appState.attributeFilter[keyPath: keyPath] = $0 }
        )
    }

    var body: some View {
        let text = FilterText(appState.appLanguage)
        // Videos and documents are listed only with Show Other Files.
        let kinds = GalleryAttributeFilter.Kind.allCases.filter {
            appState.showsOtherFiles || ($0 != .videos && $0 != .documents)
        }
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(text.title)
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                if !appState.isViewingTrash {
                    Button(text.clear) {
                        appState.attributeFilter = GalleryAttributeFilter()
                    }
                    .controlSize(.small)
                    .disabled(!appState.attributeFilter.isActive)
                }
            }

            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                // How the folder is ordered, then what it shows.
                GridRow {
                    rowTitle(appState.localized(.sortBy))
                    HStack(spacing: 6) {
                        FilterSegmentRow(
                            title: appState.localized(.sortBy),
                            selection: Binding(get: { appState.sortField }, set: { appState.setSortField($0) }),
                            options: GallerySortField.allCases,
                            label: { appState.sortFieldTitle($0) }
                        )
                        SortDirectionButton()
                    }
                }
                // The trash only sorts.
                if !appState.isViewingTrash {
                GridRow {
                    Divider().gridCellColumns(2)
                }
                row(text.kind, selection: binding(\.kind), options: kinds, label: text.label)
                row(text.orientation, selection: binding(\.orientation),
                    options: GalleryAttributeFilter.Orientation.allCases, label: text.label)
                row(text.longEdge, selection: binding(\.pixelSize),
                    options: GalleryAttributeFilter.PixelSize.allCases, label: text.label)
                row(text.dateAdded, selection: binding(\.addedDate),
                    options: GalleryAttributeFilter.AddedDate.allCases, label: text.label)
                row(text.fileSize, selection: binding(\.fileSize),
                    options: GalleryAttributeFilter.FileSize.allCases, label: text.label)
                row(text.cameraRaw, selection: binding(\.cameraRaw),
                    options: GalleryAttributeFilter.CameraRaw.allCases, label: text.label)
                }
            }

            if !appState.isViewingTrash {
                Divider()

                Toggle(appState.localized(.showOtherFiles), isOn: $appState.showsOtherFiles)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 12))
            }
        }
        .padding(16)
        // At least 500pt; wider when a language's labels need it.
        .frame(minWidth: 500)
        .fixedSize()
        .lightboxPopoverSurface()
    }

    private func row<Option: Hashable>(
        _ title: String,
        selection: Binding<Option>,
        options: [Option],
        label: @escaping (Option) -> String
    ) -> some View {
        GridRow {
            rowTitle(title)
            FilterSegmentRow(title: title, selection: selection, options: options, label: label)
        }
    }

    /// One line at its natural width: the segments take the rest.
    private func rowTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(LightboxColorTokens.secondaryText)
            .lineLimit(1)
            .fixedSize()
            .gridColumnAlignment(.trailing)
    }
}

/// Ascending or descending, as one arrow beside the sort fields.
struct SortDirectionButton: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        Button {
            appState.toggleSortDirection()
        } label: {
            Image(systemName: appState.sortDirection == .ascending ? "arrow.up" : "arrow.down")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(LightboxColorTokens.primaryText)
                .frame(width: 26, height: 26)
                .background(LightboxColorTokens.primaryText.opacity(FilterSegmentThumb.trackOpacity), in: Capsule(style: .continuous))
                .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(LightboxButtonHoverStyle(shape: Capsule(style: .continuous)))
        .help(appState.sortDirectionTitle)
        .accessibilityLabel(appState.sortDirectionTitle)
    }
}

/// One filter's choices as equal segments that fill the row, with the scope
/// toggle's selected capsule. Native segmented controls keep their fitted
/// width, which left every row ending somewhere else.
struct FilterSegmentRow<Option: Hashable>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var selectionNamespace
    var title: String
    @Binding var selection: Option
    var options: [Option]
    var label: (Option) -> String

    var body: some View {
        FilterSegmentsLayout(spacing: 2, inset: 12) {
            ForEach(options, id: \.self) { option in
                segment(option)
            }
        }
        .padding(2)
        .frame(maxWidth: .infinity)
        .background(Capsule(style: .continuous).fill(LightboxColorTokens.primaryText.opacity(FilterSegmentThumb.trackOpacity)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    private func segment(_ option: Option) -> some View {
        let isSelected = selection == option
        return Button {
            withAnimation(MotionTokens.ifAllowed(MotionTokens.quick, reduceMotion: reduceMotion)) {
                selection = option
            }
        } label: {
            // Sized for the selected (semibold) label either way, so choosing
            // an option never nudges the row.
            ZStack {
                Text(label(option)).font(.system(size: 11, weight: .semibold)).hidden()
                Text(label(option))
                    .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? LightboxColorTokens.primaryText : LightboxColorTokens.secondaryText)
            }
                .lineLimit(1)
                .fixedSize()
                .frame(maxWidth: .infinity)
                .frame(height: 22)
                .background {
                    if isSelected {
                        FilterSegmentThumb()
                            .matchedGeometryEffect(id: "filterSegmentSelection", in: selectionNamespace)
                    }
                }
                .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(LightboxButtonHoverStyle(shape: Capsule(style: .continuous)))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// The chosen segment as a raised pill on the recessed track, as a native
/// segmented control draws it: the control surface, a hairline and a soft
/// shadow, so the choice reads by depth rather than by a darker grey.
struct FilterSegmentThumb: View {
    static let trackOpacity = 0.06
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = Capsule(style: .continuous)
        shape
            .fill(LightboxColorTokens.control.opacity(colorScheme == .dark ? 0.9 : 1))
            .overlay {
                shape.strokeBorder(LightboxColorTokens.primaryText.opacity(colorScheme == .dark ? 0.1 : 0.05), lineWidth: 0.5)
            }
            .shadow(color: .black.opacity(colorScheme == .dark ? 0.3 : 0.1), radius: 1.5, y: 0.5)
    }
}

/// Lays segments out in a row with at least `inset` on each side of every
/// label, then shares what is left of the row equally, so long labels such as
/// "Dimensions" keep the same margins as short ones and the row still fills.
struct FilterSegmentsLayout: Layout {
    var spacing: CGFloat
    var inset: CGFloat

    private func minimumWidths(_ subviews: Subviews) -> [CGFloat] {
        subviews.map { $0.sizeThatFits(.unspecified).width + inset * 2 }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let needed = minimumWidths(subviews).reduce(0, +) + spacing * CGFloat(max(0, subviews.count - 1))
        let height = subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0
        // An unbounded proposal (a container measuring flexibility) gets the needed width.
        let proposed = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? needed
        return CGSize(width: max(needed, proposed), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let widths = minimumWidths(subviews)
        let needed = widths.reduce(0, +) + spacing * CGFloat(max(0, subviews.count - 1))
        let extra = max(0, bounds.width - needed) / CGFloat(max(1, subviews.count))
        var x = bounds.minX
        for (subview, width) in zip(subviews, widths) {
            let size = CGSize(width: width + extra, height: bounds.height)
            subview.place(at: CGPoint(x: x, y: bounds.minY), proposal: ProposedViewSize(size))
            x += size.width + spacing
        }
    }
}
