import SwiftUI
import UniformTypeIdentifiers
import PhotosUI
import MessageUI

// MARK: - Fichiers joints (gardés dans l'app, par date)

enum FichiersSupp {
    static func dossier(_ date: String) -> URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let d = base.appendingPathComponent("Suppleances", isDirectory: true).appendingPathComponent(date, isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    static func url(_ date: String, _ p: PieceJointe) -> URL {
        dossier(date).appendingPathComponent(p.id, isDirectory: true).appendingPathComponent(p.nom)
    }

    static func importer(_ source: URL, date: String) -> PieceJointe? {
        let acces = source.startAccessingSecurityScopedResource()
        defer { if acces { source.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: source) else { return nil }
        return importer(data: data, nom: source.lastPathComponent, date: date)
    }

    static func importer(data: Data, nom: String, date: String) -> PieceJointe? {
        let p = PieceJointe(nom: nom.isEmpty ? "fichier" : nom)
        let u = url(date, p)
        do {
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: u)
            return p
        } catch { return nil }
    }

    static func supprimer(_ date: String, _ p: PieceJointe) {
        try? FileManager.default.removeItem(at: url(date, p).deletingLastPathComponent())
    }

    static func supprimerTout(_ date: String) {
        try? FileManager.default.removeItem(at: dossier(date))
    }
}

// MARK: - Construction du plan, du PDF et du courriel

enum ConstructeurSupp {
    /// Canevas de départ : une section par période de la journée, avec le groupe et l'activité prévue.
    static func nouveau(_ date: String, _ m: Moteur, destinataire: String) -> PlanSuppleance {
        var plan = PlanSuppleance(date: date, destinataire: destinataire)
        for x in m.items(date) where !x.debut.isEmpty {
            let heures = D.hm(x.debut) + (x.fin.isEmpty ? "" : "–" + D.hm(x.fin))
            let titre = (x.periode.map { $0.nom + " · " } ?? "") + heures
            switch x.type {
            case .cours:
                var texte = ""
                if x.annule {
                    texte = "Cours annulé."
                } else if let pt = m.texte(x.place) {
                    texte = "Activité prévue : \(pt.titre) (\(pt.cours.lowercased()))" + (pt.etape.isEmpty ? "" : "\nÉtape : \(pt.etape)") + "\n\n"
                }
                let g = (x.groupe?.nom ?? "Cours") + (x.local.isEmpty ? "" : " · local \(x.local)")
                plan.blocs.append(BlocSuppleance(titre: titre, groupe: g, texte: texte))
            case .libre:
                plan.blocs.append(BlocSuppleance(titre: titre, groupe: "", texte: "Période libre."))
            case .evenement:
                guard let e = x.evenement else { continue }
                plan.blocs.append(BlocSuppleance(titre: heures, groupe: e.titre + (e.lieu.isEmpty ? "" : " · \(e.lieu)"), texte: ""))
            }
        }
        return plan
    }

    static func titre(_ plan: PlanSuppleance) -> String {
        "Suppléance – " + D.long(plan.date)
    }

    private static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\n", with: "<br>")
    }

    private static func lien(_ s: String) -> String {
        let u = s.hasPrefix("http") ? s : "https://" + s
        return "<a href=\"\(esc(u))\">\(esc(s))</a>"
    }

    static func html(_ plan: PlanSuppleance, jour: String) -> String {
        var h = """
        <html><head><meta charset="utf-8"><style>
        body { font-family: -apple-system, Helvetica, sans-serif; font-size: 12pt; color: #1f2621; }
        h1 { font-size: 20pt; margin: 0 0 2pt 0; }
        .sous { color: #555; margin: 0 0 14pt 0; }
        .bloc { border: 1px solid #c9c7bf; border-radius: 6pt; padding: 8pt 10pt; margin: 0 0 10pt 0; page-break-inside: avoid; }
        .tete { font-weight: bold; font-size: 13pt; }
        .groupe { font-weight: bold; color: #2e4637; }
        .petit { font-size: 10.5pt; color: #333; margin-top: 4pt; }
        a { color: #1d4f91; }
        </style></head><body>
        <h1>\(esc(titre(plan)))</h1>
        <p class="sous">\(esc(jour))</p>
        """
        if !plan.consignes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !plan.fichiers.isEmpty {
            h += "<div class=\"bloc\"><div class=\"tete\">Consignes générales</div><div>\(esc(plan.consignes))</div>"
            if !plan.fichiers.isEmpty {
                h += "<div class=\"petit\">Pièces jointes : " + plan.fichiers.map { esc($0.nom) }.joined(separator: ", ") + "</div>"
            }
            h += "</div>"
        }
        for b in plan.blocs {
            h += "<div class=\"bloc\"><div class=\"tete\">\(esc(b.titre))"
            if !b.groupe.isEmpty { h += " — <span class=\"groupe\">\(esc(b.groupe))</span>" }
            h += "</div>"
            if !b.texte.isEmpty { h += "<div>\(esc(b.texte))</div>" }
            if !b.liens.isEmpty { h += "<div class=\"petit\">Liens : " + b.liens.map(lien).joined(separator: "<br>") + "</div>" }
            if !b.fichiers.isEmpty { h += "<div class=\"petit\">Pièces jointes : " + b.fichiers.map { esc($0.nom) }.joined(separator: ", ") + "</div>" }
            h += "</div>"
        }
        h += "</body></html>"
        return h
    }

    /// PDF lettre (8,5 × 11), découpé en pages automatiquement.
    @MainActor static func pdf(_ plan: PlanSuppleance, jour: String) -> URL? {
        let fmt = UIMarkupTextPrintFormatter(markupText: html(plan, jour: jour))
        let r = UIPrintPageRenderer()
        r.addPrintFormatter(fmt, startingAtPageAt: 0)
        let page = CGRect(x: 0, y: 0, width: 612, height: 792)
        r.setValue(NSValue(cgRect: page), forKey: "paperRect")
        r.setValue(NSValue(cgRect: page.insetBy(dx: 42, dy: 42)), forKey: "printableRect")
        let data = NSMutableData()
        UIGraphicsBeginPDFContextToData(data, page, [kCGPDFContextTitle as String: titre(plan)])
        r.prepare(forDrawingPages: NSRange(location: 0, length: max(1, r.numberOfPages)))
        for i in 0..<max(1, r.numberOfPages) {
            UIGraphicsBeginPDFPage()
            r.drawPage(at: i, in: UIGraphicsGetPDFContextBounds())
        }
        UIGraphicsEndPDFContext()
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("Suppleance \(plan.date).pdf")
        do { try data.write(to: u); return u } catch { return nil }
    }

    static func toutesLesPieces(_ plan: PlanSuppleance) -> [URL] {
        (plan.fichiers + plan.blocs.flatMap { $0.fichiers }).map { FichiersSupp.url(plan.date, $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }
}

// MARK: - Liste des suppléances (Plus)

struct SuppleancesView: View {
    @EnvironmentObject var store: Store
    @State private var choixDate = false
    @State private var date = Date()
    @State private var ouvert: CleId?

    var body: some View {
        List {
            Section {
                Button { date = Date(); choixDate = true } label: {
                    Label("Nouvelle suppléance", systemImage: "plus")
                }
            } footer: {
                Text("Planif prépare l’horaire de la journée, période par période. Tu ajoutes tes consignes, des liens et des fichiers, puis tu l’envoies en PDF ou par courriel.")
            }
            let plans = store.data.suppleances.values.sorted { $0.date > $1.date }
            if !plans.isEmpty {
                Section("Mes suppléances") {
                    ForEach(plans, id: \.date) { p in
                        Button { ouvert = CleId(id: p.date) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(D.long(p.date)).font(.headline).foregroundStyle(.primary)
                                let n = p.fichiers.count + p.blocs.reduce(0) { $0 + $1.fichiers.count }
                                Text("\(p.blocs.count) période\(p.blocs.count > 1 ? "s" : "")" + (n > 0 ? " · \(n) fichier\(n > 1 ? "s" : "")" : ""))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .onDelete { idx in
                        let dates = idx.map { plans[$0].date }
                        dates.forEach { FichiersSupp.supprimerTout($0) }
                        store.maj { d in dates.forEach { d.suppleances[$0] = nil } }
                    }
                }
            }
        }
        .navigationTitle("Suppléance")
        .navigationBarTitleDisplayMode(.inline)
        .barreVerte()
        .sheet(isPresented: $choixDate) {
            NavigationStack {
                Form {
                    DatePicker("Journée", selection: $date, displayedComponents: .date)
                        .datePickerStyle(.graphical)
                    let iso = D.iso(date)
                    let m = store.moteur
                    Text(m.jourCycle(iso).map { m.etiquetteJour($0) } ?? "Pas d’école ce jour-là").font(.subheadline)
                }
                .navigationTitle("Quelle journée?")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Annuler") { choixDate = false } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Créer") {
                            choixDate = false
                            let iso = D.iso(date)
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { ouvert = CleId(id: iso) }
                        }
                    }
                }
            }
        }
        .sheet(item: $ouvert) { SuppleanceEditeur(date: $0.id) }
    }
}

// MARK: - Éditeur

private enum Cible: Equatable { case general, bloc(String) }

struct SuppleanceEditeur: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let date: String

    @State private var plan = PlanSuppleance(date: "")
    @State private var pret = false
    @State private var cible: Cible = .general
    @State private var choixFichier = false
    @State private var choixPhoto = false
    @State private var photos: [PhotosPickerItem] = []
    @State private var saisieLien = false
    @State private var nouveauLien = ""
    @State private var partage: [URL]?
    @State private var courriel: CourrielSupp?
    @State private var erreur: String?
    @State private var recommencer = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Courriel du suppléant ou du secrétariat", text: $plan.destinataire)
                        .keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
                } header: { Text("Envoyer à") }

                Section {
                    TextEditor(text: $plan.consignes).frame(minHeight: 90)
                    piecesEtLiens(fichiers: plan.fichiers, liens: nil, cibleIci: .general)
                } header: { Text("Consignes générales") } footer: {
                    Text("Ex. : surveillance, code du local, élèves à surveiller, où trouver le matériel.")
                }

                if plan.blocs.isEmpty {
                    Section {
                        Text("Aucune période ce jour-là. Écris tes consignes plus haut.").foregroundStyle(.secondary)
                    }
                }

                ForEach($plan.blocs) { $b in
                    Section {
                        TextEditor(text: $b.texte).frame(minHeight: 110)
                        piecesEtLiens(fichiers: b.fichiers, liens: b.liens, cibleIci: .bloc(b.id))
                    } header: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(b.titre)
                            if !b.groupe.isEmpty {
                                Text(b.groupe).font(.headline).foregroundStyle(.primary).textCase(nil)
                            }
                        }
                    }
                }

                Section {
                    Button("Refaire le canevas à partir de l’horaire", role: .destructive) { recommencer = true }
                }
            }
            .navigationTitle(D.long(date))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fermer") { enregistrer(); dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Menu {
                        Button { envoyerCourriel() } label: { Label("Envoyer par courriel", systemImage: "envelope") }
                        Button { exporterPDF() } label: { Label("Exporter en PDF", systemImage: "doc.richtext") }
                    } label: { Label("Envoyer", systemImage: "square.and.arrow.up") }
                }
            }
            .fileImporter(isPresented: $choixFichier, allowedContentTypes: [.item], allowsMultipleSelection: true) { r in
                guard case .success(let urls) = r else { return }
                let ps = urls.compactMap { FichiersSupp.importer($0, date: date) }
                ajouter(ps)
                if ps.count < urls.count { erreur = "Certains fichiers n’ont pas pu être ajoutés." }
            }
            .photosPicker(isPresented: $choixPhoto, selection: $photos, maxSelectionCount: 10, matching: .images)
            .onChange(of: photos) { _, items in
                guard !items.isEmpty else { return }
                let ici = cible
                Task {
                    var ps: [PieceJointe] = []
                    for (i, it) in items.enumerated() {
                        if let data = try? await it.loadTransferable(type: Data.self),
                           let img = UIImage(data: data), let jpg = img.jpegData(compressionQuality: 0.8),
                           let p = FichiersSupp.importer(data: jpg, nom: "photo-\(D.hhmm(Date()).replacingOccurrences(of: ":", with: ""))-\(i + 1).jpg", date: date) {
                            ps.append(p)
                        }
                    }
                    await MainActor.run {
                        cible = ici
                        ajouter(ps)
                        photos = []
                    }
                }
            }
            .alert("Ajouter un lien", isPresented: $saisieLien) {
                TextField("https://…", text: $nouveauLien)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Ajouter") {
                    let l = nouveauLien.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !l.isEmpty, case .bloc(let id) = cible, let i = plan.blocs.firstIndex(where: { $0.id == id }) {
                        plan.blocs[i].liens.append(l)
                    } else if !l.isEmpty {
                        plan.consignes += (plan.consignes.isEmpty ? "" : "\n") + l
                    }
                    nouveauLien = ""
                }
                Button("Annuler", role: .cancel) { nouveauLien = "" }
            }
            .alert("Refaire le canevas?", isPresented: $recommencer) {
                Button("Refaire", role: .destructive) {
                    let garde = plan
                    var neuf = ConstructeurSupp.nouveau(date, store.moteur, destinataire: garde.destinataire)
                    neuf.consignes = garde.consignes
                    neuf.fichiers = garde.fichiers
                    plan.blocs.flatMap { $0.fichiers }.forEach { FichiersSupp.supprimer(date, $0) }
                    plan = neuf
                }
                Button("Annuler", role: .cancel) {}
            } message: {
                Text("Les textes, liens et fichiers des périodes seront effacés. Les consignes générales restent.")
            }
            .alert("Oups", isPresented: Binding(get: { erreur != nil }, set: { if !$0 { erreur = nil } })) {
                Button("OK") {}
            } message: { Text(erreur ?? "") }
            .sheet(isPresented: Binding(get: { partage != nil }, set: { if !$0 { partage = nil } })) {
                if let partage { FeuillePartage(items: partage).ignoresSafeArea() }
            }
            .sheet(item: $courriel) { c in
                VueCourriel(c: c).ignoresSafeArea()
            }
            .onAppear {
                guard !pret else { return }
                pret = true
                if let p = store.data.suppleances[date] {
                    plan = p
                } else {
                    let dernier = store.data.suppleances.values.sorted { $0.date > $1.date }.first?.destinataire ?? ""
                    plan = ConstructeurSupp.nouveau(date, store.moteur, destinataire: dernier)
                }
            }
        }
        .interactiveDismissDisabled()
    }

    // Liens et fichiers d'une section, avec le bouton « Ajouter »
    @ViewBuilder private func piecesEtLiens(fichiers: [PieceJointe], liens: [String]?, cibleIci: Cible) -> some View {
        ForEach(liens ?? [], id: \.self) { l in
            HStack {
                Label(l, systemImage: "link").lineLimit(1).font(.subheadline)
                Spacer()
                Button(role: .destructive) { retirerLien(l, de: cibleIci) } label: { Image(systemName: "xmark.circle") }
                    .buttonStyle(.borderless).accessibilityLabel("Retirer le lien")
            }
        }
        ForEach(fichiers) { p in
            HStack {
                Label(p.nom, systemImage: icone(p.nom)).lineLimit(1).font(.subheadline)
                Spacer()
                Button(role: .destructive) { retirer(p, de: cibleIci) } label: { Image(systemName: "xmark.circle") }
                    .buttonStyle(.borderless).accessibilityLabel("Retirer le fichier")
            }
        }
        Menu {
            Button { cible = cibleIci; choixFichier = true } label: { Label("Fichier", systemImage: "doc") }
            Button { cible = cibleIci; choixPhoto = true } label: { Label("Photo", systemImage: "photo") }
            if liens != nil {
                Button { cible = cibleIci; saisieLien = true } label: { Label("Lien", systemImage: "link") }
            }
        } label: {
            Label("Ajouter un fichier, une photo ou un lien", systemImage: "paperclip").font(.subheadline)
        }
    }

    private func icone(_ nom: String) -> String {
        let ext = (nom as NSString).pathExtension.lowercased()
        if ["jpg", "jpeg", "png", "heic"].contains(ext) { return "photo" }
        if ext == "pdf" { return "doc.richtext" }
        if ["mp3", "m4a", "wav", "aif", "aiff"].contains(ext) { return "music.note" }
        return "doc"
    }

    private func ajouter(_ ps: [PieceJointe]) {
        guard !ps.isEmpty else { return }
        switch cible {
        case .general: plan.fichiers += ps
        case .bloc(let id):
            if let i = plan.blocs.firstIndex(where: { $0.id == id }) { plan.blocs[i].fichiers += ps } else { plan.fichiers += ps }
        }
    }

    private func retirer(_ p: PieceJointe, de c: Cible) {
        FichiersSupp.supprimer(date, p)
        switch c {
        case .general: plan.fichiers.removeAll { $0.id == p.id }
        case .bloc(let id):
            if let i = plan.blocs.firstIndex(where: { $0.id == id }) { plan.blocs[i].fichiers.removeAll { $0.id == p.id } }
        }
    }

    private func retirerLien(_ l: String, de c: Cible) {
        if case .bloc(let id) = c, let i = plan.blocs.firstIndex(where: { $0.id == id }) {
            plan.blocs[i].liens.removeAll { $0 == l }
        }
    }

    private func enregistrer() {
        let p = plan
        store.maj { d in d.suppleances[p.date] = p }
    }

    private var jourTexte: String {
        let m = store.moteur
        return m.jourCycle(date).map { m.etiquetteJour($0) } ?? ""
    }

    private func exporterPDF() {
        enregistrer()
        guard let pdf = ConstructeurSupp.pdf(plan, jour: jourTexte) else { erreur = "Le PDF n’a pas pu être créé."; return }
        partage = [pdf] + ConstructeurSupp.toutesLesPieces(plan)
    }

    private func envoyerCourriel() {
        enregistrer()
        guard let pdf = ConstructeurSupp.pdf(plan, jour: jourTexte) else { erreur = "Le PDF n’a pas pu être créé."; return }
        let pieces = [pdf] + ConstructeurSupp.toutesLesPieces(plan)
        if MFMailComposeViewController.canSendMail() {
            courriel = CourrielSupp(a: plan.destinataire, sujet: ConstructeurSupp.titre(plan),
                                    corps: ConstructeurSupp.html(plan, jour: jourTexte), pieces: pieces)
        } else {
            // Pas de compte dans l'app Mail : on passe par la feuille de partage (Gmail, Outlook…).
            partage = pieces
        }
    }
}

// MARK: - Partage et courriel

struct FeuillePartage: UIViewControllerRepresentable {
    let items: [URL]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

struct CourrielSupp: Identifiable {
    let id = UUID()
    let a: String
    let sujet: String
    let corps: String
    let pieces: [URL]
}

struct VueCourriel: UIViewControllerRepresentable {
    let c: CourrielSupp
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coord { Coord(fermer: { dismiss() }) }

    func makeUIViewController(context: Context) -> MFMailComposeViewController {
        let vc = MFMailComposeViewController()
        vc.mailComposeDelegate = context.coordinator
        if !c.a.isEmpty { vc.setToRecipients(c.a.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == " " }).map(String.init)) }
        vc.setSubject(c.sujet)
        vc.setMessageBody(c.corps, isHTML: true)
        for u in c.pieces {
            if let data = try? Data(contentsOf: u) {
                let mime = UTType(filenameExtension: u.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
                vc.addAttachmentData(data, mimeType: mime, fileName: u.lastPathComponent)
            }
        }
        return vc
    }

    func updateUIViewController(_ vc: MFMailComposeViewController, context: Context) {}

    final class Coord: NSObject, MFMailComposeViewControllerDelegate {
        let fermer: () -> Void
        init(fermer: @escaping () -> Void) { self.fermer = fermer }
        func mailComposeController(_ controller: MFMailComposeViewController, didFinishWith result: MFMailComposeResult, error: Error?) {
            fermer()
        }
    }
}
