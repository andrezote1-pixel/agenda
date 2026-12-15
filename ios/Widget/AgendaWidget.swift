// Widget da Agenda: os itens de hoje na tela inicial e na tela bloqueada.
import WidgetKit
import SwiftUI

struct Entrada: TimelineEntry {
  let date: Date
  let itens: [Item]
}

struct Fonte: TimelineProvider {
  func placeholder(in c: Context) -> Entrada {
    Entrada(date: Date(), itens: [])
  }
  func getSnapshot(in c: Context, completion: @escaping (Entrada) -> Void) {
    completion(Entrada(date: Date(), itens: Agenda.carregar()))
  }
  func getTimeline(in c: Context, completion: @escaping (Timeline<Entrada>) -> Void) {
    Task {
      let itens = await Agenda.baixar(timeout: 8) ?? Agenda.carregar()
      let agora = Date(), cal = Agenda.cal
      let amanha = cal.startOfDay(for: cal.date(byAdding: .day, value: 1, to: agora)!)
      // Atualiza quando cada compromisso termina (para riscar) e à meia-noite.
      var marcos = Set<Date>([agora, amanha])
      for i in Agenda.doDia(Agenda.hoje(), itens) { if let t = i.termino, t > agora, t < amanha { marcos.insert(t) } }
      let entradas = marcos.sorted().map { Entrada(date: $0, itens: itens) }
      let proxima = min(amanha, agora.addingTimeInterval(30 * 60))
      completion(Timeline(entries: entradas, policy: .after(proxima)))
    }
  }
}

extension Color {
  init(hex: UInt32) {
    self.init(red: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255, blue: Double(hex & 255) / 255)
  }
  static let tinta = Color(hex: 0x1d2b45)
  static let suave = Color(hex: 0x6b7a95)
  static let azul = Color(hex: 0x2f7cf6)
}

struct Fundo: View {
  var body: some View {
    LinearGradient(colors: [Color(hex: 0xeef4ff), Color(hex: 0xd9e7ff)], startPoint: .topLeading, endPoint: .bottomTrailing)
  }
}

struct Linha: View {
  let i: Item
  let agora: Date
  var compacta = false
  var body: some View {
    let r = i.riscado(agora)
    HStack(spacing: 6) {
      RoundedRectangle(cornerRadius: 2).fill(Color(hex: Agenda.cores[i.cat] ?? 0x7a879f)).frame(width: 3.5)
      if !i.hora.isEmpty {
        Text(Agenda.hh(i.hora)).font(.system(size: compacta ? 11 : 12, weight: .semibold)).monospacedDigit()
          .foregroundColor(.azul).frame(minWidth: compacta ? 30 : 36, alignment: .leading)
      }
      Text(i.titulo).font(.system(size: compacta ? 12 : 13, weight: .medium)).lineLimit(1)
        .strikethrough(r).foregroundColor(r ? Color.suave.opacity(0.7) : Color.tinta)
      Spacer(minLength: 0)
    }
    .frame(height: compacta ? 17 : 20)
  }
}

struct Cabecalho: View {
  let agora: Date
  let pendentes: Int
  var body: some View {
    let c = Agenda.cal.dateComponents([.day, .weekday], from: agora)
    let wd = ["DOM", "SEG", "TER", "QUA", "QUI", "SEX", "SÁB"][(c.weekday ?? 1) - 1]
    HStack(alignment: .firstTextBaseline, spacing: 6) {
      Text(wd).font(.system(size: 12, weight: .bold)).foregroundColor(.azul)
      Text("\(c.day ?? 1)").font(.system(size: 22, weight: .bold)).foregroundColor(.tinta)
      Spacer()
      Text(pendentes == 0 ? "tudo feito" : "\(pendentes) a fazer").font(.system(size: 11, weight: .medium)).foregroundColor(.suave)
    }
  }
}

struct WidgetTela: View {
  @Environment(\.widgetFamily) var familia
  let e: Entrada

  var body: some View {
    let hoje = Agenda.dia(e.date)
    let todos = Agenda.doDia(hoje, e.itens)
    let pend = todos.filter { !$0.riscado(e.date) }
    // Primeiro o que falta; o que já foi riscado vai para o fim.
    let ordem = pend + todos.filter { $0.riscado(e.date) }
    Group {
      switch familia {
      case .accessoryInline:
        Text(pend.first.map { ($0.hora.isEmpty ? "" : Agenda.hh($0.hora) + " ") + $0.titulo } ?? "Agenda livre hoje")
      case .accessoryCircular:
        ZStack {
          AccessoryWidgetBackground()
          VStack(spacing: 0) {
            Text("\(pend.count)").font(.system(size: 20, weight: .bold))
            Text("a fazer").font(.system(size: 9))
          }
        }
      case .accessoryRectangular:
        VStack(alignment: .leading, spacing: 1) {
          if pend.isEmpty { Text("Agenda livre hoje").font(.headline) }
          ForEach(pend.prefix(3)) { i in
            Text((i.hora.isEmpty ? "• " : Agenda.hh(i.hora) + " ") + i.titulo).font(.system(size: 13, weight: .medium)).lineLimit(1)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      default:
        let lim = familia == .systemSmall ? 4 : familia == .systemMedium ? 5 : familia == .systemExtraLarge ? 14 : 12
        VStack(alignment: .leading, spacing: familia == .systemSmall ? 3 : 4) {
          Cabecalho(agora: e.date, pendentes: pend.count)
          if todos.isEmpty {
            Spacer()
            Text("Nada marcado para hoje").font(.system(size: 13)).foregroundColor(.suave)
          }
          ForEach(ordem.prefix(lim)) { i in Linha(i: i, agora: e.date, compacta: familia == .systemSmall) }
          if ordem.count > lim {
            Text("+ \(ordem.count - lim)").font(.system(size: 11, weight: .medium)).foregroundColor(.suave)
          }
          Spacer(minLength: 0)
        }
      }
    }
    .widgetURL(URL(string: "\(Agenda.scheme)://dia/\(hoje)"))
    .fundo(familia)
  }
}

extension View {
  @ViewBuilder func fundo(_ f: WidgetFamily) -> some View {
    let acessorio = f == .accessoryInline || f == .accessoryCircular || f == .accessoryRectangular
    if #available(iOSApplicationExtension 17.0, *) {
      if acessorio { containerBackground(for: .widget) { Color.clear } }
      else { containerBackground(for: .widget) { Fundo() } }
    } else {
      if acessorio { self } else { padding().background(Fundo()) }
    }
  }
}

@main
struct AgendaWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "AgendaHoje", provider: Fonte()) { WidgetTela(e: $0) }
      .configurationDisplayName("Agenda de hoje")
      .description("Os compromissos do dia, riscando o que já passou.")
      .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular, .accessoryInline, .accessoryCircular])
  }
}
