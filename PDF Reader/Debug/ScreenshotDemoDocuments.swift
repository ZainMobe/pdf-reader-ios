#if DEBUG
import PDFKit
import UIKit

struct ScreenshotDemoFile {
    let key: ScreenshotDemoDocuments.Key
    let title: String
    let url: URL
    let text: String
    let pageCount: Int
}

enum ScreenshotDemoDocuments {
    enum Key: String, CaseIterable {
        case lease, report, invoice, receipt, offer, itinerary, paper, insurance
    }

    static let leaseSignaturePage = 2
    static let leaseSignatureCenter = CGPoint(x: 0.5, y: 0.78)

    static func makeAll(in directory: URL) -> [ScreenshotDemoFile] {
        Key.allCases.compactMap { key in
            let builder = DemoPDFBuilder()
            let title: String
            switch key {
            case .lease: title = "Residential Lease Agreement"; lease(builder)
            case .report: title = "Q3 Market Report"; report(builder)
            case .invoice: title = "Invoice INV-2041"; invoice(builder)
            case .receipt: title = "Scan · Dec 8, 2026"; receipt(builder)
            case .offer: title = "Offer Letter - Product Designer"; offer(builder)
            case .itinerary: title = "Lisbon Trip Itinerary"; itinerary(builder)
            case .paper: title = "Sleep and Memory - Study Notes"; paper(builder)
            case .insurance: title = "Home Insurance Policy"; insurance(builder)
            }
            let url = directory.appending(path: "demo-\(key.rawValue).pdf")
            let data = builder.finish()
            do { try data.write(to: url, options: .atomic) } catch { return nil }
            if key == .report { annotateReport(at: url) }
            let pages = PDFDocument(url: url)?.pageCount ?? builder.pageCount
            return ScreenshotDemoFile(key: key, title: title, url: url, text: builder.plainText, pageCount: pages)
        }
    }

    static let signatureImage: UIImage = {
        let text = "Jordan Avery" as NSString
        let font = UIFont(name: "SnellRoundhand-Bold", size: 96) ?? UIFont.italicSystemFont(ofSize: 96)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: UIColor(red: 0.07, green: 0.13, blue: 0.42, alpha: 1),
        ]
        let size = text.size(withAttributes: attributes)
        let canvas = CGSize(width: ceil(size.width) + 40, height: ceil(size.height) + 16)
        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        return UIGraphicsImageRenderer(size: canvas, format: format).image { _ in
            text.draw(at: CGPoint(x: 20, y: 8), withAttributes: attributes)
        }
    }()

    private static func lease(_ b: DemoPDFBuilder) {
        let accent = UIColor(red: 0.12, green: 0.25, blue: 0.48, alpha: 1)
        b.band(color: accent, kicker: "ALDER STREET PROPERTIES LLC", title: "Residential Lease Agreement")
        b.paragraph("This Residential Lease Agreement is made on December 4, 2026 between Alder Street Properties LLC (the Landlord) and Jordan Avery (the Tenant) for the home at 418 Alder Street, Unit 3B, Portland, Oregon.")
        b.heading("1. Term", color: accent)
        b.paragraph("The lease runs for twelve months, starting January 1, 2027 and ending December 31, 2027. After that it continues month to month unless either party gives notice under section 7.")
        b.heading("2. Rent", color: accent)
        b.paragraph("Rent is $1,850 per month, due on the 1st of each month. Rent received after the 5th carries a late fee of $75. Payment is made by bank transfer to the account named in the welcome letter.")
        b.heading("3. Security Deposit", color: accent)
        b.paragraph("The Tenant pays a security deposit of $2,400 before move-in. The Landlord holds the deposit in a separate account and returns it within 31 days of move-out, less any unpaid rent and the cost of repairs beyond normal wear and tear. An itemised statement is sent with any deduction.")
        b.heading("4. Utilities", color: accent)
        b.paragraph("The Landlord pays for water, sewer and waste collection. The Tenant pays for electricity, gas and internet, and sets up those accounts before the start date.")
        b.heading("5. Pets", color: accent)
        b.paragraph("One cat or one dog under 40 lb is allowed with a one-time pet fee of $300. The Tenant is responsible for any damage caused by a pet.")
        b.newPage()
        b.heading("6. Care of the Home", color: accent)
        b.paragraph("The Tenant keeps the home clean, reports leaks and faults promptly, and does not make alterations without written consent. The Landlord completes urgent repairs within 48 hours and other repairs within 14 days of a written request.")
        b.heading("7. Ending the Lease", color: accent)
        b.paragraph("Either party may end the lease at the end of the term by giving 60 days written notice. If the Tenant leaves before the end of the term, the Tenant pays rent until a new tenant moves in, up to a maximum of two months.")
        b.heading("8. Entry", color: accent)
        b.paragraph("The Landlord gives at least 24 hours notice before entering the home, except in an emergency. Entry is between 9 am and 6 pm on weekdays unless the Tenant agrees otherwise.")
        b.heading("9. Renters Insurance", color: accent)
        b.paragraph("The Tenant keeps renters insurance with at least $100,000 of liability cover for the whole term and gives the Landlord proof of cover by January 15, 2027.")
        b.heading("10. Parking and Storage", color: accent)
        b.paragraph("Parking space 12 and storage locker B4 are included in the rent. Bicycles are kept in the bike room on the ground floor.")
        b.heading("11. Quiet Hours", color: accent)
        b.paragraph("Quiet hours are from 10 pm to 7 am. The Tenant makes sure guests follow the building rules attached as Schedule A.")
        b.newPage()
        b.heading("12. Whole Agreement", color: accent)
        b.paragraph("This document and Schedule A are the whole agreement between the parties. Changes are only valid when made in writing and signed by both parties.")
        b.heading("Summary of Key Terms", color: accent)
        b.table(
            columns: ["Item", "Detail"],
            widths: [0.4, 0.6],
            rows: [
                ["Monthly rent", "$1,850, due on the 1st"],
                ["Security deposit", "$2,400, returned within 31 days"],
                ["Term", "January 1, 2027 to December 31, 2027"],
                ["Notice to end", "60 days, in writing"],
                ["Pet fee", "$300, one time"],
            ],
            accent: accent
        )
        b.heading("Signatures", color: accent)
        b.paragraph("By signing below, both parties agree to the terms of this lease.")
        b.signatureLine(centerYFraction: leaseSignatureCenter.y + 0.035, label: "Tenant signature - Jordan Avery", dateLabel: "Date: December 11, 2026")
        b.footerNote("Alder Street Properties LLC - 418 Alder Street, Portland, Oregon")
    }

    private static func report(_ b: DemoPDFBuilder) {
        let accent = UIColor(red: 0.80, green: 0.13, blue: 0.11, alpha: 1)
        b.band(color: accent, kicker: "LUMEN RETAIL GROUP - OCTOBER 2026", title: "Q3 Market Report")
        b.paragraph("Third-quarter revenue reached $18.4 million, up 14 percent on the same quarter last year. Growth came mainly from the online store, which now brings in 46 percent of all sales.")
        b.heading("Highlights", color: accent)
        b.bullets([
            "Online orders grew 31 percent, helped by same-day delivery in six new cities.",
            "Gross margin improved from 38.2 to 41.5 percent after the supplier contracts were renewed.",
            "Customer returns fell to 4.1 percent, the lowest rate in three years.",
            "Two stores closed in July; both leases ended without penalty.",
        ])
        b.heading("Revenue by Quarter ($ millions)", color: accent)
        b.barChart(values: [("Q4 25", 15.2), ("Q1 26", 15.9), ("Q2 26", 17.1), ("Q3 26", 18.4)], accent: accent)
        b.heading("What Changed", color: accent)
        b.paragraph("The move to a single warehouse cut average delivery time from 3.4 days to 1.9 days. Faster delivery is the main reason repeat purchases rose to 52 percent of orders.")
        b.newPage()
        b.heading("Regional Results", color: accent)
        b.table(
            columns: ["Region", "Revenue", "Change"],
            widths: [0.4, 0.3, 0.3],
            rows: [
                ["West", "$6.9 M", "+18%"],
                ["Central", "$5.2 M", "+11%"],
                ["East", "$4.8 M", "+9%"],
                ["Online only", "$1.5 M", "+42%"],
            ],
            accent: accent
        )
        b.heading("Risks", color: accent)
        b.paragraph("Shipping costs rose 6 percent in September and are expected to rise again in the holiday season. A second carrier contract is under review and a decision is due by November 20, 2026.")
        b.heading("Outlook for Q4", color: accent)
        b.paragraph("The forecast for the fourth quarter is revenue between $21 million and $22.5 million. The plan depends on holiday stock arriving by November 6 and on hiring 40 seasonal staff for the warehouse.")
        b.heading("Next Steps", color: accent)
        b.bullets([
            "Approve the second carrier contract by November 20.",
            "Open same-day delivery in Denver and Austin before the holidays.",
            "Review store hours in the Central region in January.",
        ])
        b.footerNote("Lumen Retail Group - Internal report")
    }

    private static func invoice(_ b: DemoPDFBuilder) {
        let accent = UIColor(red: 0.05, green: 0.45, blue: 0.40, alpha: 1)
        b.band(color: accent, kicker: "HARBOR & PINE STUDIO", title: "Invoice INV-2041")
        b.keyValues([
            ("Billed to", "Brightwell Coffee Co."),
            ("Invoice date", "December 1, 2026"),
            ("Payment due", "January 15, 2027"),
            ("Project", "Brand refresh and packaging"),
        ])
        b.table(
            columns: ["Description", "Qty", "Amount"],
            widths: [0.58, 0.14, 0.28],
            rows: [
                ["Brand strategy workshop", "1", "$1,200.00"],
                ["Logo and identity design", "1", "$2,100.00"],
                ["Packaging design, 3 sizes", "3", "$1,050.00"],
                ["Print-ready files and guide", "1", "$300.00"],
                ["Subtotal", "", "$4,650.00"],
                ["Tax (4.5%)", "", "$209.25"],
                ["Total due", "", "$4,859.25"],
            ],
            accent: accent,
            boldLastRow: true
        )
        b.heading("Payment", color: accent)
        b.paragraph("Please pay $4,859.25 by bank transfer by January 15, 2027 and quote INV-2041. A late fee of 1.5 percent per month applies to overdue balances.")
        b.heading("Notes", color: accent)
        b.paragraph("Thank you for working with Harbor & Pine Studio. Final artwork is released when this invoice is paid in full.")
        b.footerNote("Harbor & Pine Studio - 27 Quay Lane, Seattle, Washington")
    }

    private static func receipt(_ b: DemoPDFBuilder) {
        b.scannedReceipt(
            store: "CEDAR & NAIL HARDWARE",
            lines: [
                ("Date", "12/08/2026  14:32"),
                ("Receipt", "#004-58213"),
                ("", ""),
                ("Paint roller set", "$14.99"),
                ("Interior paint 1 gal", "$38.50"),
                ("Painter's tape x2", "$11.98"),
                ("Drop cloth 9x12", "$9.49"),
                ("Wall filler 8 oz", "$6.25"),
                ("", ""),
                ("Subtotal", "$81.21"),
                ("Sales tax", "$0.00"),
                ("TOTAL", "$81.21"),
                ("", ""),
                ("Paid by card", "**** 0000"),
                ("Returns within", "30 days"),
            ]
        )
    }

    private static func offer(_ b: DemoPDFBuilder) {
        let accent = UIColor(red: 0.36, green: 0.22, blue: 0.62, alpha: 1)
        b.band(color: accent, kicker: "FERNHILL LABS", title: "Offer of Employment")
        b.paragraph("Dear Jordan,")
        b.paragraph("We are pleased to offer you the position of Product Designer at Fernhill Labs, starting on February 2, 2027. You will report to the Head of Design and work from our Portland studio three days a week.")
        b.heading("Compensation", color: accent)
        b.keyValues([
            ("Base salary", "$104,000 per year"),
            ("Signing bonus", "$5,000, paid with the first salary"),
            ("Annual bonus", "Up to 10 percent of base salary"),
            ("Paid time off", "22 days plus public holidays"),
        ])
        b.heading("Benefits", color: accent)
        b.bullets([
            "Health, dental and vision cover from the first day.",
            "Retirement plan with a 4 percent company match.",
            "$1,500 a year for courses, books and conferences.",
        ])
        b.heading("Next Steps", color: accent)
        b.paragraph("This offer is open until December 18, 2026. To accept, sign and return this letter. We will then send the onboarding pack and equipment order form.")
        b.signatureLine(centerYFraction: 0.86, label: "Accepted by", dateLabel: "Date")
        b.footerNote("Fernhill Labs - People team")
    }

    private static func itinerary(_ b: DemoPDFBuilder) {
        let accent = UIColor(red: 0.89, green: 0.47, blue: 0.10, alpha: 1)
        b.band(color: accent, kicker: "TRIP PLAN - MARCH 2027", title: "Lisbon, 5 Days")
        b.keyValues([
            ("Outbound", "March 12, 2027 - departs 18:40"),
            ("Return", "March 17, 2027 - departs 11:15"),
            ("Hotel", "Casa do Largo, Alfama - 5 nights"),
            ("Booking ref", "LX-7Q4M2"),
        ])
        b.heading("Day by Day", color: accent)
        b.table(
            columns: ["Day", "Plan"],
            widths: [0.22, 0.78],
            rows: [
                ["Fri 12", "Arrive, check in, dinner near the hotel"],
                ["Sat 13", "Alfama walk, tile museum, sunset viewpoint"],
                ["Sun 14", "Day trip to Sintra, train at 9:10"],
                ["Mon 15", "Belem, riverside cycle path, food market"],
                ["Tue 16", "Free morning, cooking class at 16:00"],
                ["Wed 17", "Check out by 9:00, airport transfer"],
            ],
            accent: accent
        )
        b.heading("To Do Before Leaving", color: accent)
        b.bullets([
            "Check passports are valid until September 2027.",
            "Book the Sintra palace tickets by March 1.",
            "Confirm the airport transfer two days before.",
        ])
        b.footerNote("Trip plan - prices and times may change")
    }

    private static func paper(_ b: DemoPDFBuilder) {
        let accent = UIColor(red: 0.10, green: 0.42, blue: 0.70, alpha: 1)
        b.band(color: accent, kicker: "PSYCHOLOGY 204 - STUDY NOTES", title: "Sleep and Memory")
        b.paragraph("These notes summarise the unit on how sleep supports learning. They cover the stages of sleep, what each stage does for memory, and practical study advice that follows from the findings.")
        b.heading("Stages of Sleep", color: accent)
        b.paragraph("A night of sleep moves through cycles of about 90 minutes. Each cycle has light sleep, deep slow-wave sleep and REM sleep. Deep sleep is longest early in the night; REM periods grow longer toward morning.")
        b.heading("What Each Stage Does", color: accent)
        b.bullets([
            "Slow-wave sleep strengthens memory for facts and events learned that day.",
            "REM sleep helps with skills, patterns and linking new ideas to old ones.",
            "Short naps of 20 minutes restore attention but add little long-term memory.",
        ])
        b.heading("Hours of Sleep and Recall", color: accent)
        b.barChart(values: [("5 h", 54), ("6 h", 63), ("7 h", 74), ("8 h", 81)], accent: accent)
        b.heading("Study Advice", color: accent)
        b.paragraph("Review new material in the evening and sleep a full night before a test. Spacing study over several days, with sleep in between, beats one long session the night before.")
        b.footerNote("Study notes - Unit 6")
    }

    private static func insurance(_ b: DemoPDFBuilder) {
        let accent = UIColor(red: 0.15, green: 0.50, blue: 0.25, alpha: 1)
        b.band(color: accent, kicker: "NORTHGATE MUTUAL", title: "Home Insurance Policy")
        b.keyValues([
            ("Policy number", "HM-2207-4418"),
            ("Insured home", "418 Alder Street, Unit 3B"),
            ("Cover period", "January 1, 2027 to December 31, 2027"),
            ("Annual premium", "$412.00"),
            ("Renewal deadline", "December 20, 2026"),
        ])
        b.heading("What Is Covered", color: accent)
        b.table(
            columns: ["Cover", "Limit", "Excess"],
            widths: [0.46, 0.30, 0.24],
            rows: [
                ["Personal belongings", "$40,000", "$250"],
                ["Liability", "$100,000", "None"],
                ["Temporary housing", "$12,000", "None"],
                ["Bicycles away from home", "$2,000", "$100"],
            ],
            accent: accent
        )
        b.heading("How to Claim", color: accent)
        b.paragraph("Report a loss within 30 days. Keep receipts and photos of damaged items. Most claims under $1,000 are paid within five working days.")
        b.footerNote("Northgate Mutual - Policy schedule")
    }

    private static func annotateReport(at url: URL) {
        guard let pdf = PDFDocument(url: url), let page = pdf.page(at: 0) else { return }
        let marks: [(String, UIColor)] = [
            ("up 14 percent on the same quarter last year", .systemYellow),
            ("Gross margin improved from 38.2 to 41.5 percent", .systemGreen),
            ("cut average delivery time from 3.4 days to 1.9 days", .systemPink),
        ]
        for (phrase, color) in marks {
            for selection in pdf.findString(phrase, withOptions: [.caseInsensitive]) {
                for line in selection.selectionsByLine() {
                    guard let linePage = line.pages.first else { continue }
                    let annotation = PDFAnnotation(bounds: line.bounds(for: linePage), forType: .highlight, withProperties: nil)
                    annotation.color = color.withAlphaComponent(0.4)
                    linePage.addAnnotation(annotation)
                }
            }
        }
        let bounds = page.bounds(for: .mediaBox)
        let note = PDFAnnotation(
            bounds: CGRect(x: bounds.maxX - 28, y: bounds.maxY - 268, width: 22, height: 22),
            forType: .text,
            withProperties: nil
        )
        note.contents = "Check the margin figure with finance before Friday."
        note.color = UIColor.systemYellow.withAlphaComponent(0.8)
        note.iconType = .note
        page.addAnnotation(note)
        pdf.write(to: url)
    }
}

final class DemoPDFBuilder {
    private let pageRect = CGRect(x: 0, y: 0, width: 612, height: 792)
    private let margin: CGFloat = 54
    private var y: CGFloat = 54
    private var texts: [String] = []
    private(set) var pageCount = 0
    private var commands: [(UIGraphicsPDFRendererContext) -> Void] = []

    private var contentWidth: CGFloat { pageRect.width - margin * 2 }
    private let ink = UIColor(white: 0.13, alpha: 1)
    private let muted = UIColor(white: 0.42, alpha: 1)

    var plainText: String { texts.joined(separator: "\n") }

    init() { beginPage() }

    func finish() -> Data {
        let renderer = UIGraphicsPDFRenderer(bounds: pageRect, format: UIGraphicsPDFRendererFormat())
        let commands = self.commands
        return renderer.pdfData { context in
            for command in commands { command(context) }
        }
    }

    private func beginPage() {
        pageCount += 1
        y = margin
        commands.append { $0.beginPage() }
    }

    func newPage() { beginPage() }

    private func ensure(_ height: CGFloat) {
        if y + height > pageRect.height - margin - 24 { beginPage() }
    }

    private func attributed(_ text: String, font: UIFont, color: UIColor, alignment: NSTextAlignment = .left) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineSpacing = 3
        return NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
    }

    @discardableResult
    private func draw(_ text: String, font: UIFont, color: UIColor, x: CGFloat? = nil, width: CGFloat? = nil,
                      alignment: NSTextAlignment = .left, advance: Bool = true, record: Bool = true) -> CGFloat {
        let originX = x ?? margin
        let boxWidth = width ?? contentWidth
        let string = attributed(text, font: font, color: color, alignment: alignment)
        let height = ceil(string.boundingRect(with: CGSize(width: boxWidth, height: .greatestFiniteMagnitude),
                                              options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).height)
        if advance { ensure(height) }
        let rect = CGRect(x: originX, y: y, width: boxWidth, height: height)
        commands.append { _ in string.draw(with: rect, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil) }
        if record, !text.isEmpty { texts.append(text) }
        if advance { y += height }
        return height
    }

    func band(color: UIColor, kicker: String, title: String) {
        let bandRect = CGRect(x: 0, y: 0, width: pageRect.width, height: 150)
        commands.append { context in
            color.setFill()
            context.cgContext.fill(bandRect)
        }
        y = 46
        draw(kicker, font: .systemFont(ofSize: 10.5, weight: .semibold), color: UIColor.white.withAlphaComponent(0.85))
        y += 8
        draw(title, font: .systemFont(ofSize: 30, weight: .bold), color: .white)
        y = bandRect.maxY + 26
    }

    func heading(_ text: String, color: UIColor) {
        ensure(60)
        y += 8
        draw(text, font: .systemFont(ofSize: 14.5, weight: .bold), color: color)
        y += 6
    }

    func paragraph(_ text: String) {
        draw(text, font: .systemFont(ofSize: 11.5), color: ink)
        y += 10
    }

    func bullets(_ items: [String]) {
        for item in items {
            let font = UIFont.systemFont(ofSize: 11.5)
            draw("\u{2022}", font: font, color: ink, x: margin + 4, width: 12, advance: false, record: false)
            draw(item, font: font, color: ink, x: margin + 20, width: contentWidth - 20)
            y += 5
        }
        y += 6
    }

    func keyValues(_ pairs: [(String, String)]) {
        for (key, value) in pairs {
            ensure(22)
            draw(key, font: .systemFont(ofSize: 11, weight: .semibold), color: muted, width: 150, advance: false)
            draw(value, font: .systemFont(ofSize: 11.5), color: ink, x: margin + 160, width: contentWidth - 160)
            y += 7
        }
        y += 10
    }

    func table(columns: [String], widths: [CGFloat], rows: [[String]], accent: UIColor, boldLastRow: Bool = false) {
        let rowHeight: CGFloat = 26
        ensure(rowHeight * CGFloat(rows.count + 1) + 10)
        let top = y
        let headerRect = CGRect(x: margin, y: top, width: contentWidth, height: rowHeight)
        commands.append { context in
            accent.withAlphaComponent(0.12).setFill()
            context.cgContext.fill(headerRect)
        }
        func cells(_ values: [String], at rowY: CGFloat, font: UIFont, color: UIColor) {
            var x = margin
            for (index, value) in values.enumerated() {
                let width = contentWidth * widths[index]
                let saved = y
                y = rowY + 7
                let last = index == values.count - 1 && values.count > 2
                draw(value, font: font, color: color, x: x + 8, width: width - 16, alignment: last ? .right : .left, advance: false)
                y = saved
                x += width
            }
        }
        cells(columns, at: top, font: .systemFont(ofSize: 10.5, weight: .bold), color: accent)
        for (index, row) in rows.enumerated() {
            let rowY = top + rowHeight * CGFloat(index + 1)
            let isLast = index == rows.count - 1
            cells(row, at: rowY, font: .systemFont(ofSize: 11, weight: boldLastRow && isLast ? .bold : .regular), color: ink)
            let lineY = rowY + rowHeight
            let left = margin, right = margin + contentWidth
            commands.append { context in
                UIColor(white: 0.85, alpha: 1).setStroke()
                context.cgContext.setLineWidth(0.5)
                context.cgContext.move(to: CGPoint(x: left, y: lineY))
                context.cgContext.addLine(to: CGPoint(x: right, y: lineY))
                context.cgContext.strokePath()
            }
        }
        y = top + rowHeight * CGFloat(rows.count + 1) + 16
    }

    func barChart(values: [(String, Double)], accent: UIColor) {
        let height: CGFloat = 130
        ensure(height + 30)
        let top = y
        let maxValue = values.map(\.1).max() ?? 1
        let slot = contentWidth / CGFloat(values.count)
        for (index, item) in values.enumerated() {
            let barHeight = CGFloat(item.1 / maxValue) * (height - 24)
            let rect = CGRect(x: margin + slot * CGFloat(index) + slot * 0.22, y: top + height - barHeight, width: slot * 0.56, height: barHeight)
            let alpha = 0.45 + 0.55 * CGFloat(index + 1) / CGFloat(values.count)
            commands.append { _ in
                accent.withAlphaComponent(alpha).setFill()
                UIBezierPath(roundedRect: rect, byRoundingCorners: [.topLeft, .topRight], cornerRadii: CGSize(width: 5, height: 5)).fill()
            }
            let saved = y
            y = rect.minY - 16
            let valueText = item.1 == item.1.rounded() ? String(Int(item.1)) : String(item.1)
            draw(valueText, font: .systemFont(ofSize: 10.5, weight: .semibold), color: ink, x: rect.minX - 20, width: rect.width + 40, alignment: .center, advance: false, record: false)
            y = top + height + 5
            draw(item.0, font: .systemFont(ofSize: 10), color: muted, x: rect.minX - 20, width: rect.width + 40, alignment: .center, advance: false, record: false)
            y = saved
        }
        y = top + height + 30
    }

    func signatureLine(centerYFraction: CGFloat, label: String, dateLabel: String) {
        let lineY = pageRect.height * centerYFraction
        let width: CGFloat = 250
        let left = (pageRect.width - width) / 2
        commands.append { context in
            UIColor(white: 0.2, alpha: 1).setStroke()
            context.cgContext.setLineWidth(0.8)
            context.cgContext.move(to: CGPoint(x: left, y: lineY))
            context.cgContext.addLine(to: CGPoint(x: left + width, y: lineY))
            context.cgContext.strokePath()
        }
        let saved = y
        y = lineY + 6
        draw(label, font: .systemFont(ofSize: 10), color: muted, x: left, width: width, alignment: .center, advance: false)
        y = lineY + 22
        draw(dateLabel, font: .systemFont(ofSize: 10), color: muted, x: left, width: width, alignment: .center, advance: false)
        y = max(saved, lineY + 44)
    }

    func footerNote(_ text: String) {
        let saved = y
        y = pageRect.height - margin + 6
        draw(text, font: .systemFont(ofSize: 9), color: muted, alignment: .center, advance: false, record: false)
        y = saved
    }

    func scannedReceipt(store: String, lines: [(String, String)]) {
        let page = pageRect
        let paper = CGRect(x: 146, y: 70, width: 320, height: 640)
        let font = UIFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        let bold = UIFont.monospacedSystemFont(ofSize: 15, weight: .bold)
        let ink = UIColor(white: 0.16, alpha: 1)
        texts.append(store)
        for line in lines where !line.0.isEmpty { texts.append("\(line.0) \(line.1)") }
        commands.append { context in
            let cg = context.cgContext
            UIColor(red: 0.42, green: 0.36, blue: 0.30, alpha: 1).setFill()
            cg.fill(page)
            cg.saveGState()
            cg.translateBy(x: page.midX, y: page.midY)
            cg.rotate(by: -0.035)
            cg.translateBy(x: -page.midX, y: -page.midY)
            cg.setShadow(offset: CGSize(width: 0, height: 6), blur: 18, color: UIColor.black.withAlphaComponent(0.45).cgColor)
            UIColor(red: 0.97, green: 0.96, blue: 0.93, alpha: 1).setFill()
            cg.fill(paper)
            cg.setShadow(offset: .zero, blur: 0, color: nil)
            let center = NSMutableParagraphStyle()
            center.alignment = .center
            (store as NSString).draw(in: CGRect(x: paper.minX, y: paper.minY + 34, width: paper.width, height: 24),
                                     withAttributes: [.font: bold, .foregroundColor: ink, .paragraphStyle: center])
            ("27 Mill Road - Open 7 days" as NSString).draw(
                in: CGRect(x: paper.minX, y: paper.minY + 58, width: paper.width, height: 20),
                withAttributes: [.font: UIFont.monospacedSystemFont(ofSize: 11, weight: .regular), .foregroundColor: ink, .paragraphStyle: center])
            var rowY = paper.minY + 104
            let right = NSMutableParagraphStyle()
            right.alignment = .right
            for line in lines {
                if line.0.isEmpty {
                    ink.withAlphaComponent(0.5).setStroke()
                    cg.setLineWidth(0.8)
                    cg.setLineDash(phase: 0, lengths: [4, 4])
                    cg.move(to: CGPoint(x: paper.minX + 26, y: rowY + 9))
                    cg.addLine(to: CGPoint(x: paper.maxX - 26, y: rowY + 9))
                    cg.strokePath()
                    cg.setLineDash(phase: 0, lengths: [])
                } else {
                    let rowFont = line.0 == "TOTAL" ? bold : font
                    (line.0 as NSString).draw(in: CGRect(x: paper.minX + 26, y: rowY, width: paper.width - 52, height: 22),
                                              withAttributes: [.font: rowFont, .foregroundColor: ink])
                    (line.1 as NSString).draw(in: CGRect(x: paper.minX + 26, y: rowY, width: paper.width - 52, height: 22),
                                              withAttributes: [.font: rowFont, .foregroundColor: ink, .paragraphStyle: right])
                }
                rowY += 30
            }
            ("THANK YOU" as NSString).draw(in: CGRect(x: paper.minX, y: paper.maxY - 60, width: paper.width, height: 22),
                                           withAttributes: [.font: bold, .foregroundColor: ink, .paragraphStyle: center])
            cg.restoreGState()
        }
    }
}
#endif
