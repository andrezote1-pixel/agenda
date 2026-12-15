// Agenda do André — app nativo para iPhone e iPad.
// A tela é a própria agenda (o site), dentro do app; o app cuida das notificações,
// do widget, da atualização em segundo plano e do uso sem internet.
import SwiftUI
import UIKit
import WebKit
import UserNotifications
import BackgroundTasks
import WidgetKit

@main
struct AgendaApp: App {
  @UIApplicationDelegateAdaptor(AppDelegate.self) var delegate
  @Environment(\.scenePhase) var fase
  @State var pedirLink = Agenda.defaults.string(forKey: "token") == nil
  @State var link = ""

  var body: some Scene {
    WindowGroup {
      WebTela()
        .ignoresSafeArea()
        .background(Color(red: 0.91, green: 0.95, blue: 1.0))
        .preferredColorScheme(.light)
        .onOpenURL { Web.shared.abrir(url: $0) }
        .alert("Link de acesso", isPresented: $pedirLink) {
          TextField("Cole aqui o link da agenda", text: $link)
          Button("Entrar") { Web.shared.usar(link: link) }
          Button("Agora não", role: .cancel) {}
        } message: {
          Text("Cole o seu link da agenda (o que termina em #k=…). É só desta vez.")
        }
        .onAppear {
          if pedirLink, let c = UIPasteboard.general.string, c.contains("k=") { link = c }
        }
    }
    .onChange(of: fase) { f in
      if f == .active { Web.shared.voltou(); Avisos.pedirPermissao() }
      if f == .background { AppDelegate.agendarAtualizacao() }
    }
  }
}

// MARK: - App, notificações e segundo plano

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
  static let tarefa = "com.andre.agenda.atualizar"

  func application(_ app: UIApplication, didFinishLaunchingWithOptions o: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
    let c = UNUserNotificationCenter.current()
    c.delegate = self
    let feito = UNNotificationAction(identifier: "feito", title: "Feito ✓", options: [])
    let visto = UNNotificationAction(identifier: "feito", title: "Já vi ✓", options: [])
    let nao = UNNotificationAction(identifier: "nao", title: "Ainda não", options: [])
    c.setNotificationCategories([
      UNNotificationCategory(identifier: "ITEM", actions: [feito], intentIdentifiers: []),
      UNNotificationCategory(identifier: "SERIE", actions: [visto, nao], intentIdentifiers: []),
    ])
    BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.tarefa, using: nil) { t in
      Self.agendarAtualizacao()
      let job = Task {
        if let itens = await Agenda.baixar() { await Avisos.agendar(itens); WidgetCenter.shared.reloadAllTimelines() }
        t.setTaskCompleted(success: true)
      }
      t.expirationHandler = { job.cancel() }
    }
    Self.agendarAtualizacao()
    return true
  }

  static func agendarAtualizacao() {
    let r = BGAppRefreshTaskRequest(identifier: tarefa)
    r.earliestBeginDate = Date(timeIntervalSinceNow: 30 * 60)
    try? BGTaskScheduler.shared.submit(r)
  }

  // Notificação com o app aberto: mostra mesmo assim.
  func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification) async -> UNNotificationPresentationOptions {
    [.banner, .list, .sound]
  }

  // Toque na notificação ou nos botões dela.
  func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse) async {
    let info = r.notification.request.content.userInfo
    let id = info["id"] as? String ?? ""
    let dia = info["data"] as? String ?? ""
    switch r.actionIdentifier {
    case "feito":
      guard !id.isEmpty else { return }
      let aberto = await MainActor.run { Web.shared.feito(id) }
      if !aberto { await Agenda.marcarFeito(id) }
      await Avisos.agendar(Agenda.carregar())
      WidgetCenter.shared.reloadAllTimelines()
    case "nao":
      break
    default:
      if !dia.isEmpty { await MainActor.run { Web.shared.ir(para: dia) } }
    }
  }
}

// MARK: - A tela (o site dentro do app)

struct WebTela: UIViewRepresentable {
  func makeUIView(context: Context) -> WKWebView { Web.shared.view }
  func updateUIView(_ v: WKWebView, context: Context) {}
}

@MainActor
final class Web: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
  static let shared = Web()
  let view: WKWebView
  private var pronto = false
  private var pendente: [String] = []
  private var ultimo = Data()
  private var tentouOffline = false

  private static let ponte = """
  (function(){
    if(window.__nativo)return;window.__nativo=1;
    var st=document.createElement('style');st.textContent='#cNot{display:none!important}';document.head.appendChild(st);
    var ult='';
    function manda(){try{var p=JSON.stringify({url:S.url||'',items:S.items.filter(function(i){return !i.del})});
      if(p!==ult){ult=p;webkit.messageHandlers.agenda.postMessage(p)}}catch(e){}}
    window.__manda=manda;
    if(typeof window.save==='function'){var o=window.save;window.save=function(){var r=o.apply(this,arguments);setTimeout(manda,0);return r}}
    document.addEventListener('visibilitychange',function(){if(document.hidden)manda()});
    setInterval(manda,20000);manda();
    window.__feito=function(id){var i=S.items.find(function(x){return x.id===id});if(!i)return;
      i.feito=true;i.upd=Date.now();i._dirty=1;save();render();sync()};
    window.__ir=function(d){try{cur=d;S.view='dia';save();render()}catch(e){}};
  })();
  """

  override init() {
    let cfg = WKWebViewConfiguration()
    cfg.limitsNavigationsToAppBoundDomains = true   // libera o modo off-line (service worker)
    cfg.websiteDataStore = .default()
    cfg.userContentController.addUserScript(WKUserScript(source: Web.ponte, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
    view = WKWebView(frame: .zero, configuration: cfg)
    super.init()
    cfg.userContentController.add(self, name: "agenda")
    view.navigationDelegate = self
    view.uiDelegate = self
    view.isOpaque = false
    view.backgroundColor = UIColor(red: 0.91, green: 0.95, blue: 1.0, alpha: 1)
    view.scrollView.backgroundColor = view.backgroundColor
    view.scrollView.contentInsetAdjustmentBehavior = .never
    view.allowsBackForwardNavigationGestures = false
    carregar()
  }

  private var endereco: URL {
    var s = Agenda.site.absoluteString
    if let t = Agenda.defaults.string(forKey: "token") { s += "#k=" + t }
    return URL(string: s)!
  }

  func carregar() {
    pronto = false; tentouOffline = false
    view.load(URLRequest(url: endereco, cachePolicy: .reloadRevalidatingCacheData, timeoutInterval: 15))
  }

  func usar(link: String) {
    guard let r = link.range(of: "[0-9a-f]{16,64}", options: .regularExpression) else { return }
    Agenda.defaults.set(String(link[r]), forKey: "token")
    carregar()
  }

  func voltou() {
    if pronto { view.evaluateJavaScript("try{render();sync()}catch(e){}") }
    guardarCopiaOffline()
  }

  /// Retorna false se a agenda não está carregada (aí o app marca direto no servidor).
  func feito(_ id: String) -> Bool {
    guard pronto else { return false }
    view.evaluateJavaScript("window.__feito&&__feito(\(js(id)))")
    return true
  }

  func ir(para dia: String) {
    let cmd = "window.__ir&&__ir(\(js(dia)))"
    if pronto { view.evaluateJavaScript(cmd) } else { pendente.append(cmd) }
  }

  func abrir(url: URL) {   // agendaandre://dia/2026-12-15 (vem do widget)
    if url.host == "dia", let d = url.pathComponents.last, d.count == 10 { ir(para: d) }
  }

  private func js(_ s: String) -> String {
    let d = (try? JSONSerialization.data(withJSONObject: [s])) ?? Data("[\"\"]".utf8)
    return String(String(data: d, encoding: .utf8)!.dropFirst().dropLast())
  }

  // A agenda manda os itens sempre que algo muda.
  func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
    guard let s = m.body as? String, let d = s.data(using: .utf8), d != ultimo,
          let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
    ultimo = d
    if let u = obj["url"] as? String, !u.isEmpty { Agenda.url = u }
    guard let arr = obj["items"] as? [[String: Any]], let js = try? JSONSerialization.data(withJSONObject: arr),
          let itens = Agenda.guardar(json: js) else { return }
    Task { await Avisos.agendar(itens) }
    WidgetCenter.shared.reloadAllTimelines()
  }

  func webView(_ w: WKWebView, didFinish n: WKNavigation!) {
    pronto = true
    pendente.forEach { w.evaluateJavaScript($0) }
    pendente.removeAll()
    guardarCopiaOffline()
  }

  // Sem internet: abre a última cópia guardada (mesmo endereço, então os dados continuam lá).
  func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) { offline() }
  func webView(_ w: WKWebView, didFail n: WKNavigation!, withError e: Error) { if !pronto { offline() } }

  private var copia: URL {
    FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("agenda.html")
  }
  private func offline() {
    guard !tentouOffline, let html = try? String(contentsOf: copia, encoding: .utf8) else { return }
    tentouOffline = true
    view.loadHTMLString(html, baseURL: endereco)
  }
  private func guardarCopiaOffline() {
    let destino = copia
    Task.detached {
      var r = URLRequest(url: Agenda.site.appendingPathComponent("index.html"), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
      r.httpMethod = "GET"
      if let (d, resp) = try? await URLSession.shared.data(for: r), (resp as? HTTPURLResponse)?.statusCode == 200, d.count > 5000 {
        try? d.write(to: destino, options: .atomic)
      }
    }
  }

  // Links de fora da agenda (Google Agenda, calendário, Moodle…) abrem fora do app.
  func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction) async -> WKNavigationActionPolicy {
    guard let u = a.request.url else { return .allow }
    if u.host == Agenda.site.host || ["about", "blob", "data"].contains(u.scheme ?? "") { return .allow }
    if a.targetFrame?.isMainFrame == false { return .allow }
    _ = await UIApplication.shared.open(u)
    return .cancel
  }
  func webView(_ w: WKWebView, createWebViewWith c: WKWebViewConfiguration, for a: WKNavigationAction, windowFeatures f: WKWindowFeatures) -> WKWebView? {
    if let u = a.request.url { UIApplication.shared.open(u) }
    return nil
  }
}

// MARK: - Notificações (mesmas regras do calendário)

enum Avisos {
  static func pedirPermissao() {
    UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
  }

  struct Aviso { let id: String; let quando: Date; let titulo: String; let corpo: String; let cat: String; let item: Item? ; let dia: String }

  /// 00h: resumo do dia · com horário: 1 h e 30 min antes · sem horário com aviso HH:MM: na hora ·
  /// séries: na estreia e depois "Já assistiu?" · aulas: nada. O iPhone guarda até 64, então vão os 60 mais próximos.
  static func agendar(_ itens: [Item]) async {
    let agora = Date()
    var lista: [Aviso] = []
    let cal = Agenda.cal
    let semana = ["domingo", "segunda", "terça", "quarta", "quinta", "sexta", "sábado"]

    for n in 0..<21 {
      guard let d = cal.date(byAdding: .day, value: n, to: cal.startOfDay(for: agora)) else { continue }
      let dia = Agenda.dia(d)
      let doDia = Agenda.doDia(dia, itens).filter { !$0.aula && !$0.feito && !($0.inicio != nil && !$0.aviso.isEmpty && Item.hm($0.aviso) == $0.aviso) }
      if d > agora, !doDia.isEmpty {
        let wd = semana[cal.component(.weekday, from: d) - 1]
        let c = cal.dateComponents([.day, .month], from: d)
        let linhas = doDia.prefix(6).map { ($0.hora.isEmpty ? "• " : "• " + Agenda.hh($0.hora) + " ") + $0.titulo }
        let mais = doDia.count > 6 ? "\n+ \(doDia.count - 6)" : ""
        lista.append(Aviso(id: "dia-\(dia)", quando: d,
                           titulo: "Hoje, \(wd) \(String(format: "%02d/%02d", c.day!, c.month!)) · \(doDia.count) " + (doDia.count == 1 ? "item" : "itens"),
                           corpo: linhas.joined(separator: "\n") + mais, cat: "", item: nil, dia: dia))
      }
    }

    for i in itens where !i.del && !i.feito && !i.aula {
      if i.serie {
        if let ini = i.inicio, !i.rolou { lista.append(Aviso(id: "s0-\(i.id)", quando: ini, titulo: "📺 Estreia agora", corpo: i.titulo, cat: "SERIE", item: i, dia: i.data)) }
        // "Já assistiu?" — à noite do dia e nas manhãs seguintes, até marcar.
        guard let base = Agenda.date(i.data) else { continue }
        let ini = i.inicio ?? base
        var noite = cal.date(bySettingHour: 20, minute: 0, second: 0, of: base)!
        if ini.addingTimeInterval(7200) > noite { noite = min(ini.addingTimeInterval(7200), cal.date(bySettingHour: 23, minute: 30, second: 0, of: base)!) }
        var horarios = [noite]
        for k in 1...3 { horarios.append(cal.date(bySettingHour: 9, minute: 0, second: 0, of: cal.date(byAdding: .day, value: k, to: base)!)!) }
        for (k, h) in horarios.enumerated() where h > agora {
          lista.append(Aviso(id: "sp\(k)-\(i.id)", quando: h, titulo: "📺 Já assistiu?",
                             corpo: i.titulo.replacingOccurrences(of: "❓ Já assistiu? ", with: "") + " — se não, fica para amanhã",
                             cat: "SERIE", item: i, dia: i.data))
        }
        continue
      }
      let avisoHora = !i.aviso.isEmpty && Item.hm(i.aviso) == i.aviso
      if i.inicio != nil, avisoHora, let q = Agenda.date(i.data, i.aviso) {   // aviso único na hora escolhida
        lista.append(Aviso(id: "av-\(i.id)", quando: q, titulo: i.titulo, corpo: "Às \(Agenda.hh(i.hora))", cat: "ITEM", item: i, dia: i.data))
      } else if let ini = i.inicio {
        let hr = Agenda.hh(i.hora)
        lista.append(Aviso(id: "h1-\(i.id)", quando: ini.addingTimeInterval(-3600), titulo: i.titulo, corpo: "Daqui a 1 hora · \(hr)", cat: "ITEM", item: i, dia: i.data))
        lista.append(Aviso(id: "h30-\(i.id)", quando: ini.addingTimeInterval(-1800), titulo: i.titulo, corpo: "Daqui a 30 min · \(hr)", cat: "ITEM", item: i, dia: i.data))
      } else if avisoHora, let q = Agenda.date(i.data, i.aviso) {
        lista.append(Aviso(id: "av-\(i.id)", quando: q, titulo: i.titulo, corpo: i.nota.isEmpty ? "Hoje" : i.nota, cat: "ITEM", item: i, dia: i.data))
      }
    }

    let proximos = lista.filter { $0.quando > agora }.sorted { $0.quando < $1.quando }.prefix(60)
    let c = UNUserNotificationCenter.current()
    c.removeAllPendingNotificationRequests()
    for a in proximos {
      let ct = UNMutableNotificationContent()
      ct.title = a.titulo
      ct.body = a.corpo
      ct.sound = .default
      ct.threadIdentifier = a.dia
      if !a.cat.isEmpty { ct.categoryIdentifier = a.cat }
      ct.userInfo = ["id": a.item?.id ?? "", "data": a.dia]
      let comp = Agenda.cal.dateComponents([.year, .month, .day, .hour, .minute], from: a.quando)
      let req = UNNotificationRequest(identifier: a.id, content: ct, trigger: UNCalendarNotificationTrigger(dateMatching: comp, repeats: false))
      try? await c.add(req)
    }
  }
}
