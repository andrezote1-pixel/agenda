// Compartilhado entre o app e o widget: itens da agenda, onde ficam guardados e como buscar no servidor.
import Foundation

struct Item: Codable, Hashable, Identifiable {
  var id: String
  var data: String          // yyyy-MM-dd
  var hora: String = ""     // HH:mm ou vazio
  var fim: String = ""
  var titulo: String = ""
  var cat: String = "outro"
  var aviso: String = ""
  var feito: Bool = false
  var nota: String = ""
  var del: Bool = false

  enum CodingKeys: String, CodingKey { case id, data, hora, fim, titulo, cat, aviso, feito, nota, del }

  init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    func s(_ k: CodingKeys) -> String {
      if let v = try? c.decode(String.self, forKey: k) { return v }
      if let v = try? c.decode(Double.self, forKey: k) { return String(Int(v)) }
      return ""
    }
    func b(_ k: CodingKeys) -> Bool {
      if let v = try? c.decode(Bool.self, forKey: k) { return v }
      if let v = try? c.decode(String.self, forKey: k) { return ["sim", "true", "1"].contains(v.lowercased()) }
      if let v = try? c.decode(Double.self, forKey: k) { return v != 0 }
      return false
    }
    id = s(.id); data = String(s(.data).prefix(10)); hora = Item.hm(s(.hora)); fim = Item.hm(s(.fim))
    titulo = s(.titulo); cat = s(.cat).isEmpty ? "outro" : s(.cat); aviso = s(.aviso)
    feito = b(.feito); nota = s(.nota); del = b(.del)
  }

  static func hm(_ v: String) -> String {
    let p = v.split(separator: ":")
    guard p.count >= 2, let h = Int(p[0]), let m = Int(p[1].prefix(2)) else { return "" }
    return String(format: "%02d:%02d", h, m)
  }

  var aula: Bool { cat == "fasec" || cat == "ifto" }
  var serie: Bool { cat == "serie" }
  var rolou: Bool { nota.hasPrefix("Estreou em") }

  /// Início com horário (nil se o item é do dia todo).
  var inicio: Date? { hora.isEmpty ? nil : Agenda.date(data, hora) }
  /// Fim: hora de término, ou 1 h depois do início.
  var termino: Date? {
    guard let i = inicio else { return nil }
    if !fim.isEmpty, let f = Agenda.date(data, fim) { return f > i ? f : f.addingTimeInterval(86400) }
    return i.addingTimeInterval(3600)
  }
  /// Riscado (feito à mão, ou com horário que já acabou — séries não se riscam sozinhas).
  func riscado(_ agora: Date = Date()) -> Bool {
    if feito { return true }
    if serie { return false }
    if let t = termino { return t <= agora }
    return false
  }
  var horaTexto: String {
    guard !hora.isEmpty else { return "" }
    return Agenda.hh(hora) + (fim.isEmpty ? "" : "–" + Agenda.hh(fim))
  }
}

enum Agenda {
  static let site = URL(string: "https://andrezote1-pixel.github.io/agenda/")!
  static let defaultGroup = "group.com.andre.agenda"
  static let scheme = "agendaandre"

  /// SideStore e AltStore trocam o nome do grupo (acrescentam a equipe) e listam o novo em ALTAppGroups.
  static var group: String {
    var bundles: [Bundle] = [Bundle.main]
    let app = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
    if app.pathExtension == "app", let b = Bundle(url: app) { bundles.append(b) }
    for b in bundles {
      if let gs = b.object(forInfoDictionaryKey: "ALTAppGroups") as? [String],
         let g = gs.first(where: { $0.hasPrefix(defaultGroup) }) ?? gs.first { return g }
    }
    return defaultGroup
  }
  static var defaults: UserDefaults { UserDefaults(suiteName: group) ?? .standard }

  static var url: String {
    get { defaults.string(forKey: "url") ?? "" }
    set { defaults.set(newValue, forKey: "url") }
  }

  static func carregar() -> [Item] {
    guard let d = defaults.data(forKey: "itens") else { return [] }
    return (try? JSONDecoder().decode([Item].self, from: d)) ?? []
  }
  static func guardar(_ itens: [Item]) {
    if let d = try? JSONEncoder().encode(itens.filter { !$0.del }) { defaults.set(d, forKey: "itens") }
  }
  static func guardar(json: Data) -> [Item]? {
    guard let itens = try? JSONDecoder().decode([Item].self, from: json) else { return nil }
    guardar(itens)
    return itens
  }

  /// Busca tudo no servidor (o servidor é quem manda).
  static func baixar(timeout: TimeInterval = 20) async -> [Item]? {
    guard !url.isEmpty, var c = URLComponents(string: url) else { return nil }
    c.queryItems = (c.queryItems ?? []) + [URLQueryItem(name: "a", value: "pull"), URLQueryItem(name: "since", value: "0")]
    guard let u = c.url else { return nil }
    var r = URLRequest(url: u, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
    r.httpMethod = "GET"
    guard let (d, _) = try? await URLSession.shared.data(for: r),
          let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
          let arr = obj["items"] as? [[String: Any]],
          let js = try? JSONSerialization.data(withJSONObject: arr) else { return nil }
    return guardar(json: js)
  }

  /// Marca como feito direto no servidor (quando o app não está aberto).
  static func marcarFeito(_ id: String) async {
    var itens = carregar()
    guard let k = itens.firstIndex(where: { $0.id == id }) else { return }
    itens[k].feito = true
    guardar(itens)
    guard !url.isEmpty, let u = URL(string: url) else { return }
    let it = itens[k]
    let agora = Int(Date().timeIntervalSince1970 * 1000)
    let mudanca: [String: Any] = ["id": it.id, "data": it.data, "hora": it.hora, "fim": it.fim, "titulo": it.titulo,
                                  "cat": it.cat, "aviso": it.aviso, "feito": true, "nota": it.nota, "upd": agora]
    let corpo: [String: Any] = ["a": "sync", "since": agora, "changes": [mudanca]]
    var r = URLRequest(url: u, timeoutInterval: 25)
    r.httpMethod = "POST"
    r.setValue("text/plain;charset=utf-8", forHTTPHeaderField: "Content-Type")
    r.httpBody = try? JSONSerialization.data(withJSONObject: corpo)
    _ = try? await URLSession.shared.data(for: r)
  }

  // ---------- datas ----------
  static let fuso = TimeZone(identifier: "America/Araguaina") ?? .current
  static var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = .current; return c }

  static func date(_ dia: String, _ hm: String = "") -> Date? {
    let d = dia.split(separator: "-").compactMap { Int($0) }
    guard d.count == 3 else { return nil }
    var c = DateComponents(year: d[0], month: d[1], day: d[2])
    if !hm.isEmpty {
      let h = hm.split(separator: ":").compactMap { Int($0) }
      guard h.count == 2 else { return nil }
      c.hour = h[0]; c.minute = h[1]
    }
    return cal.date(from: c)
  }
  static func dia(_ d: Date) -> String {
    let c = cal.dateComponents([.year, .month, .day], from: d)
    return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
  }
  static func hoje() -> String { dia(Date()) }
  static func hh(_ hm: String) -> String {
    let p = hm.split(separator: ":")
    guard p.count == 2 else { return hm }
    return p[1] == "00" ? "\(Int(p[0]) ?? 0)h" : "\(Int(p[0]) ?? 0)h\(p[1])"
  }

  static let rank: [String: Int] = ["contas": 0, "relatorio": 0, "helena": 1, "feriado": 2, "aniversario": 2, "pessoal": 3,
                                    "outro": 4, "ifto": 5, "fasec": 6, "serie": 7, "doutorado": 8]
  static let cores: [String: UInt32] = ["contas": 0xf0a500, "relatorio": 0xe8761a, "helena": 0xe64a9a, "pessoal": 0x2f7cf6,
                                        "doutorado": 0x8a5cf6, "feriado": 0xe5484d, "aniversario": 0xc22a2a, "outro": 0x7a879f,
                                        "fasec": 0x1a8bbd, "ifto": 0x2f9e41, "serie": 0x9b51e0]

  /// Itens do dia na mesma ordem do app: com horário primeiro, depois por categoria.
  static func doDia(_ dia: String, _ itens: [Item]) -> [Item] {
    itens.filter { !$0.del && $0.data == dia }.sorted {
      let a = $0.hora.isEmpty ? "99" : $0.hora, b = $1.hora.isEmpty ? "99" : $1.hora
      if a != b { return a < b }
      return (rank[$0.cat] ?? 4) < (rank[$1.cat] ?? 4)
    }
  }
}
