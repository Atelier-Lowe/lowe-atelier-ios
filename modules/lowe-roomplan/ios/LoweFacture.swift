// Lecture des factures dans l'iPhone, gratuite et sans internet (04/12/2026)
// 1) texte de la photo lu par Apple Vision (OCR de l'iPhone)
// 2) champs extraits par le modèle d'IA d'Apple Intelligence (framework FoundationModels, iOS 26+, iPhone 15 Pro et plus)
// Rien ne sort du téléphone. Si l'IA d'Apple n'est pas disponible, on renvoie seulement le texte lu.
import ExpoModulesCore
import Foundation
import UIKit
import Vision
#if canImport(FoundationModels)
import FoundationModels
#endif

#if canImport(FoundationModels)
@available(iOS 26.0, *)
@Generable
struct LWFactTaux {
  @Guide(description: "Taux de TVA en pourcentage, par exemple 20 ou 5.5")
  var taux: Double?
  @Guide(description: "Base hors taxe soumise à ce taux, en euros")
  var base: Double?
  @Guide(description: "Montant de TVA pour ce taux, en euros")
  var montant: Double?
}

@available(iOS 26.0, *)
@Generable
struct LWFactLigne {
  @Guide(description: "Désignation de l'article ou de la prestation")
  var designation: String
  var quantite: Double?
  @Guide(description: "Prix unitaire hors taxe en euros")
  var prixUnitaireHT: Double?
  @Guide(description: "Total de la ligne hors taxe en euros")
  var totalHT: Double?
}

@available(iOS 26.0, *)
@Generable
struct LWFactureLue {
  @Guide(description: "Nom de l'entreprise qui a émis la facture (le fournisseur). Jamais Atelier Löwe, qui est le client.")
  var fournisseur: String
  @Guide(description: "Numéro de la facture, recopié tel quel. Vide s'il n'apparaît pas.")
  var numero: String
  @Guide(description: "Date de la facture au format AAAA-MM-JJ. Vide si absente.")
  var date: String
  @Guide(description: "Date d'échéance au format AAAA-MM-JJ. Vide si absente.")
  var echeance: String
  @Guide(description: "Total hors taxe (HT) en euros")
  var montantHT: Double?
  @Guide(description: "Total de la TVA en euros")
  var montantTVA: Double?
  @Guide(description: "Total toutes taxes comprises (TTC, net à payer) en euros")
  var montantTTC: Double?
  @Guide(description: "SIRET du fournisseur (14 chiffres). Vide si absent.")
  var siret: String
  @Guide(description: "Numéro de TVA intracommunautaire du fournisseur (ex. FR12345678901). Vide si absent.")
  var tvaIntra: String
  @Guide(description: "Mode de paiement : virement, carte, cheque, especes, prelevement, lcr, autre, ou vide")
  var modePaiement: String
  @Guide(description: "facture, avoir ou ticket")
  var typeDocument: String
  @Guide(description: "Détail de la TVA par taux, s'il apparaît")
  var tvaParTaux: [LWFactTaux]
  @Guide(description: "Lignes de la facture (au plus 30)")
  var lignes: [LWFactLigne]
}
#endif

public class LoweFactureModule: Module {
  public func definition() -> ModuleDefinition {
    Name("LoweFacture")

    // L'IA d'Apple est-elle utilisable sur ce téléphone ?
    AsyncFunction("status") { () -> [String: Any] in
      return LoweFactureModule.etat()
    }

    // images : data URL (jpeg/png) des pages, 3 au plus
    AsyncFunction("read") { (images: [String]) async throws -> [String: Any] in
      let t0 = Date()
      var texte = ""
      for (i, u) in images.prefix(3).enumerated() {
        guard let img = LoweFactureModule.image(u) else { continue }
        let t = try await LoweFactureModule.ocr(img)
        texte += (i > 0 ? "\n--- page \(i + 1) ---\n" : "") + t
      }
      var out: [String: Any] = ["ok": true, "texte": texte, "etat": LoweFactureModule.etat()]
      if texte.trimmingCharacters(in: .whitespacesAndNewlines).count < 20 {
        out["ok"] = false; out["erreur"] = "texte illisible"; return out
      }
      #if canImport(FoundationModels)
      if #available(iOS 26.0, *), case .available = SystemLanguageModel.default.availability {
        do {
          out["json"] = try await LoweFactureModule.extraire(texte)
        } catch {
          out["erreurIA"] = String(describing: error)
        }
      }
      #endif
      out["ms"] = Int(Date().timeIntervalSince(t0) * 1000)
      return out
    }
  }

  static func etat() -> [String: Any] {
    #if canImport(FoundationModels)
    if #available(iOS 26.0, *) {
      switch SystemLanguageModel.default.availability {
      case .available: return ["ia": true]
      case .unavailable(let r): return ["ia": false, "raison": String(describing: r)]
      @unknown default: return ["ia": false, "raison": "inconnu"]
      }
    }
    return ["ia": false, "raison": "iOS 26 nécessaire"]
    #else
    return ["ia": false, "raison": "non compilé"]
    #endif
  }

  static func image(_ dataUrl: String) -> UIImage? {
    let b64 = dataUrl.components(separatedBy: ",").last ?? dataUrl
    guard let d = Data(base64Encoded: b64, options: .ignoreUnknownCharacters) else { return nil }
    return UIImage(data: d)
  }

  // OCR Apple Vision : lignes remises dans l'ordre de lecture (haut → bas, gauche → droite)
  static func ocr(_ img: UIImage) async throws -> String {
    guard let cg = img.cgImage else { return "" }
    return try await withCheckedThrowingContinuation { cont in
      let req = VNRecognizeTextRequest { r, err in
        if let err = err { cont.resume(throwing: err); return }
        let obs = (r.results as? [VNRecognizedTextObservation]) ?? []
        let items = obs.compactMap { o -> (CGRect, String)? in
          guard let c = o.topCandidates(1).first else { return nil }
          return (o.boundingBox, c.string)
        }
        // regroupe en lignes : même hauteur à ± la moitié d'une hauteur de texte
        var rows: [(y: CGFloat, h: CGFloat, parts: [(CGFloat, String)])] = []
        for (b, s) in items.sorted(by: { $0.0.midY > $1.0.midY }) {
          if let i = rows.firstIndex(where: { abs($0.y - b.midY) < max($0.h, b.height) * 0.5 }) {
            rows[i].parts.append((b.minX, s))
          } else {
            rows.append((b.midY, b.height, [(b.minX, s)]))
          }
        }
        let text = rows.map { $0.parts.sorted { $0.0 < $1.0 }.map { $0.1 }.joined(separator: "   ") }.joined(separator: "\n")
        cont.resume(returning: text)
      }
      req.recognitionLevel = .accurate
      req.usesLanguageCorrection = true
      req.recognitionLanguages = ["fr-FR", "en-US"]
      let h = VNImageRequestHandler(cgImage: cg, orientation: .up, options: [:])
      DispatchQueue.global(qos: .userInitiated).async {
        do { try h.perform([req]) } catch { cont.resume(throwing: error) }
      }
    }
  }

  #if canImport(FoundationModels)
  @available(iOS 26.0, *)
  static func extraire(_ texte: String) async throws -> [String: Any] {
    let session = LanguageModelSession(instructions: """
      Tu lis des factures de fournisseurs français reçues par l'Atelier Löwe (le client, à Perpignan).
      Recopie exactement les valeurs écrites sur la facture. N'invente rien : laisse vide (ou sans valeur) ce qui n'apparaît pas.
      Montants en euros, en nombres (point décimal). Dates au format AAAA-MM-JJ.
      """)
    let opts = GenerationOptions(temperature: 0)
    let r = try await session.respond(to: "Texte de la facture, lu par la reconnaissance de texte du téléphone :\n\n" + String(texte.prefix(4500)),
                                      generating: LWFactureLue.self, options: opts)
    let f = r.content
    func v(_ d: Double?) -> Any { d.map { $0 as Any } ?? NSNull() }
    return [
      "fournisseur": f.fournisseur, "numero": f.numero, "date": f.date, "echeance": f.echeance,
      "ht": v(f.montantHT), "tva": v(f.montantTVA), "ttc": v(f.montantTTC),
      "siret": f.siret, "tva_intra": f.tvaIntra, "mode_paiement": f.modePaiement.lowercased(), "type_document": f.typeDocument.lowercased(),
      "tva_taux": f.tvaParTaux.map { ["taux": v($0.taux), "base": v($0.base), "montant": v($0.montant)] },
      "lignes": f.lignes.prefix(30).map { ["designation": $0.designation, "quantite": v($0.quantite), "prix_unitaire_ht": v($0.prixUnitaireHT), "total_ht": v($0.totalHT)] }
    ]
  }
  #endif
}
