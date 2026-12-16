//
//  PhoneTabView.swift
//  Kienplayer (iOS 1.0.24 / build 24)
//
//  Dựng lại theo metadata:
//    PhoneTab: String, CaseIterable, Identifiable, RawRepresentable
//      rawValues lấy từ __swift5_reflstr: sports / tv / movies / favorites / history / about / search
//    PhoneSourceCardView(title:subtitle:accentHex:badgeText:onTap:)
//    TeamBadgeView
//
//  Đây là layout riêng cho iPhone (app gốc dùng chung dữ liệu với bản TV nhưng
//  thanh tab dưới đáy khác bản iPad/TV).
//

import SwiftUI

public enum PhoneTab: String, CaseIterable, Identifiable {
    case sports
    case tv
    case movies
    case favorites
    case history
    case about
    case search

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .sports: return "Thể thao"
        case .tv: return "Truyền hình"
        case .movies: return "Phim"
        case .favorites: return "Yêu thích"
        case .history: return "Lịch sử"
        case .about: return "Giới thiệu"
        case .search: return "Tìm kiếm"
        }
    }

    public var icon: String {
        switch self {
        case .sports: return "sportscourt"
        case .tv: return "tv"
        case .movies: return "film"
        case .favorites: return "star"
        case .history: return "clock"
        case .about: return "info.circle"
        case .search: return "magnifyingglass"
        }
    }

    public static let navigationTabs: [PhoneTab] = [
        .sports, .tv, .movies, .favorites, .history, .about
    ]
}

// MARK: - Thẻ nguồn phát (Kênh & Nhà Cung Cấp Khác)

public struct PhoneSourceCardView: View {

    public var title: String
    public var subtitle: String
    public var accentHex: String
    public var badgeText: String
    public var onTap: () -> Void

    public init(
        title: String,
        subtitle: String,
        accentHex: String,
        badgeText: String,
        onTap: @escaping () -> Void
    ) {
        self.title = title
        self.subtitle = subtitle
        self.accentHex = accentHex
        self.badgeText = badgeText
        self.onTap = onTap
    }

    public var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                Capsule()
                    .fill(Color(hex: accentHex))
                    .frame(width: 4, height: 34)

                Image(systemName: "play.fill")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.9))
                    .frame(width: 36, height: 36)
                    .background(Color(red: 0.12, green: 0.22, blue: 0.39), in: Circle())
                    .overlay(Circle().stroke(KienplayerPalette.cardBorder, lineWidth: 1))

                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.system(size: 17, weight: .bold))
                        .foregroundColor(.white)
                        .lineLimit(1)

                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundColor(KienplayerPalette.secondary)
                        .lineLimit(1)
                        .multilineTextAlignment(.leading)
                }

                Spacer(minLength: 4)

                if !badgeText.isEmpty {
                    Text(badgeText)
                        .font(.system(size: 10, weight: .heavy))
                        .foregroundColor(Color(red: 1, green: 0.57, blue: 0.66))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Color(red: 0.28, green: 0.09, blue: 0.16))
                        .clipShape(Capsule())
                }

                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(KienplayerPalette.secondary)
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 15)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(KienplayerPalette.card)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(KienplayerPalette.cardBorder, lineWidth: 1)
            )
        }
        .buttonStyle(PlainButtonStyle())
    }
}

// MARK: - Huy hiệu đội bóng (dùng cho tab Thể Thao)

public struct TeamBadgeView: View {

    public var logoURL: String?
    public var teamName: String
    public var size: CGFloat

    public init(logoURL: String?, teamName: String, size: CGFloat = 34) {
        self.logoURL = logoURL
        self.teamName = teamName
        self.size = size
    }

    public var body: some View {
        Group {
            if let logoURL = logoURL, let url = URL(string: logoURL), !logoURL.isEmpty {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image
                            .resizable()
                            .scaledToFit()
                    default:
                        placeholder
                    }
                }
            } else {
                placeholder
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().stroke(Color.white.opacity(0.12), lineWidth: 1))
    }

    private var placeholder: some View {
        ZStack {
            Circle().fill(Color.white.opacity(0.08))
            Text(String(teamName.prefix(2)).uppercased())
                .font(.system(size: size * 0.34, weight: .bold))
                .foregroundColor(.white.opacity(0.75))
                .minimumScaleFactor(0.5)
                .lineLimit(1)
        }
    }
}

// MARK: - Thanh tab kiểu iPhone

public struct PhoneTabBar: View {

    @Binding public var selection: PhoneTab

    public init(selection: Binding<PhoneTab>) {
        self._selection = selection
    }

    public var body: some View {
        HStack(spacing: 0) {
            ForEach(PhoneTab.navigationTabs) { tab in
                Button {
                    selection = tab
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: tab.icon)
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundColor(selection == tab ? .white : KienplayerPalette.secondary)
                            .frame(width: 38, height: 30)
                            .background {
                                if selection == tab {
                                    Capsule().fill(KienplayerPalette.activeGradient)
                                }
                            }
                        Text(tab.title)
                            .font(.system(size: 9, weight: selection == tab ? .bold : .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .foregroundColor(selection == tab ? .white : KienplayerPalette.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PlainButtonStyle())
            }
        }
        .padding(.top, 7)
        .padding(.bottom, 5)
        .background(
            KienplayerPalette.backgroundGradient
                .ignoresSafeArea(edges: .bottom)
        )
        .overlay(alignment: .top) { Rectangle().fill(KienplayerPalette.cardBorder).frame(height: 1) }
    }
}
