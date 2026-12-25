// Writes the emails: subject and content, in the person's language.
// Everything that comes from the database goes through esc(), because names,
// notes and dishes are typed by people.

export interface Email {
  id: string;
  to: string;
  kind: "review_case" | "review_case_late" | "price_request" | "price_decided" | "tax_refused" | "report" | "test";
  // deno-lint-ignore no-explicit-any -- each kind has its own; see the migration
  data: any;
  language: "en" | "ar";
  name_en: string | null;
  name_ar: string | null;
  place: Partial<Record<"customer_en" | "customer_ar" | "brand_en" | "brand_ar" | "branch_en" | "branch_ar", string | null>> | null;
}

const words = {
  en: {
    hello: "Hello", open: "Open Hello-Zen",
    why: "You get this email because of your role in Hello-Zen. You can switch such emails off under the bell in the app.",
    whyReport: "You asked for this report in Hello-Zen. You can stop it on the Reports page.",
    review_case: ["A guest gave {stars} of 5 stars", "A guest was not happy with their visit. Please take the case, and write down what was done."],
    review_case_late: ["Nobody has taken a case for 24 hours", "A guest gave {stars} of 5 stars, and nobody has taken the case yet. Please make sure that somebody looks at it."],
    price_request: ["A price request is waiting: {item}", "{item}: from {current} to {requested}. Please approve or reject it."],
    price_second: ["A price request needs a second approval: {item}", "{item}: from {current} to {requested}. It was approved once, and is large enough to need an Owner or Administrator."],
    price_yes: ["Your price request was approved: {item}", "{item}: from {current} to {requested}."],
    price_no: ["Your price request was rejected: {item}", "{item}: from {current} to {requested}."],
    note: "Note",
    tax_refused: ["JoFotara refused a tax invoice", "A tax invoice of {company} was refused. Open the bill to see the reason. Correct it, then send it again."],
    test: ["Hello-Zen test email", "This is a test. If you can read it, Hello-Zen can write emails."],
    report: { day: "Daily report", week: "Weekly report", month: "Monthly report" },
    group: "All brands and branches",
    sales: "Sales", bills: "Paid bills", average: "Average bill", refunds: "Refunds", tips: "Tips", tax: "Sales tax", service: "Service charge",
    discounts: "Discounts", uncollected: "Bills not collected", cancelled: "Cancelled dishes", short: "Missing in cash drawers",
    before: "before: {value}", compared: "Compared with {days}.",
    places: "Branches", dishes: "Best dishes", orders: "Orders", reviews: "Reviews", reviewsN: "{average} of 5 ({n} reviews)", cases: "Cases to solve now",
    none: "No sales in this time.",
  },
  ar: {
    hello: "مرحباً", open: "فتح هلو زن",
    why: "تصلك هذه الرسالة بسبب دورك في هلو زن. يمكنك إيقاف هذه الرسائل من الجرس في التطبيق.",
    whyReport: "طلبت هذا التقرير في هلو زن. يمكنك إيقافه من صفحة التقارير.",
    review_case: ["أعطى ضيف {stars} من 5 نجوم", "لم يكن أحد الضيوف راضياً عن زيارته. يرجى استلام الحالة وكتابة ما تم فعله."],
    review_case_late: ["حالة لم يستلمها أحد منذ 24 ساعة", "أعطى ضيف {stars} من 5 نجوم، ولم يستلم أحد الحالة بعد. يرجى التأكد من أن أحداً يتابعها."],
    price_request: ["طلب سعر بانتظار القرار: {item}", "{item}: من {current} إلى {requested}. يرجى الموافقة عليه أو رفضه."],
    price_second: ["طلب سعر يحتاج موافقة ثانية: {item}", "{item}: من {current} إلى {requested}. تمت الموافقة عليه مرة، وهو كبير بما يكفي ليحتاج موافقة المالك أو المسؤول الإداري."],
    price_yes: ["تمت الموافقة على طلب السعر: {item}", "{item}: من {current} إلى {requested}."],
    price_no: ["رُفض طلب السعر: {item}", "{item}: من {current} إلى {requested}."],
    note: "ملاحظة",
    tax_refused: ["رفضت جوفوترا فاتورة ضريبية", "رُفضت فاتورة ضريبية لشركة {company}. افتح الفاتورة لمعرفة السبب، ثم صحّحه وأرسلها من جديد."],
    test: ["رسالة تجريبية من هلو زن", "هذه رسالة تجريبية. إذا استطعت قراءتها فإن هلو زن يستطيع كتابة الرسائل."],
    report: { day: "التقرير اليومي", week: "التقرير الأسبوعي", month: "التقرير الشهري" },
    group: "كل العلامات والفروع",
    sales: "المبيعات", bills: "الفواتير المدفوعة", average: "متوسط الفاتورة", refunds: "المبالغ المستردة", tips: "الإكراميات", tax: "ضريبة المبيعات", service: "بدل الخدمة",
    discounts: "الخصومات", uncollected: "فواتير لم تُحصّل", cancelled: "أطباق ملغاة", short: "نقص في صناديق النقد",
    before: "سابقاً: {value}", compared: "المقارنة مع {days}.",
    places: "الفروع", dishes: "أفضل الأطباق", orders: "الطلبات", reviews: "التقييمات", reviewsN: "{average} من 5 (عدد التقييمات: {n})", cases: "حالات للمعالجة الآن",
    none: "لا توجد مبيعات في هذه الفترة.",
  },
};

const esc = (v: unknown) =>
  String(v ?? "").replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;").replace(/'/g, "&#39;");
const fill = (text: string, values: Record<string, unknown>) => text.replace(/\{(\w+)\}/g, (_, k) => String(values[k] ?? ""));
// Numbers keep their order inside Arabic text.
const ltr = (s: string) => `\u2066${s}\u2069`;
const money = (v: unknown, currency: string) => ltr(`${Number(v ?? 0).toFixed(3)} ${currency}`);

export function writeEmail(e: Email, appUrl: string | undefined): { subject: string; html: string } {
  const ar = e.language === "ar", w = words[e.language], d = e.data ?? {}, p = e.place ?? {};
  const pick = (en?: string | null, arabic?: string | null) => (ar ? arabic || en : en || arabic) || "";
  const day = (s: string) =>
    new Intl.DateTimeFormat(ar ? "ar-JO-u-nu-latn" : "en-GB", { dateStyle: "medium", timeZone: "UTC" }).format(new Date(`${s}T00:00:00Z`));
  const days = (a: string, b: string) => (a === b ? day(a) : `${day(a)} – ${day(b)}`);
  const place = [pick(p.brand_en, p.brand_ar) || pick(p.customer_en, p.customer_ar), pick(p.branch_en, p.branch_ar)].filter(Boolean).join(" · ");
  const values = {
    stars: d.stars, item: pick(d.item_en, d.item_ar), company: pick(d.company_en, d.company_ar),
    current: money(d.current, d.currency), requested: money(d.requested, d.currency),
  };

  let title: string, text: string, more = "";
  if (e.kind === "report") {
    title = `${w.report[d.every as "day" | "week" | "month"]}, ${days(d.from, d.to)}`;
    text = fill(w.compared, { days: days(d.before_from, d.before_to) });
    more = report(d);
  } else {
    const key = e.kind === "price_request" ? (d.second ? "price_second" : "price_request")
      : e.kind === "price_decided" ? (d.approved ? "price_yes" : "price_no") : e.kind;
    [title, text] = w[key].map((x) => fill(x, values));
    if (d.note) more = `<p style="margin:0 0 16px"><strong>${w.note}:</strong> ${esc(d.note)}</p>`;
  }

  // deno-lint-ignore no-explicit-any
  function report(d: any): string {
    const line = (label: string, v: string, before?: string) =>
      `<tr><td style="padding:6px 0;border-top:1px solid #e2e8f0">${esc(label)}</td><td style="padding:6px 0;border-top:1px solid #e2e8f0;text-align:end"><strong>${esc(v)}</strong>${
        before === undefined ? "" : `<br><span style="color:#475569;font-size:13px">${esc(fill(w.before, { value: before }))}</span>`
      }</td></tr>`;
    const table = (title: string, rows: string[]) =>
      rows.length ? `<h2 style="font-size:16px;margin:20px 0 4px">${esc(title)}</h2><table style="width:100%;border-collapse:collapse">${rows.join("")}</table>` : "";
    const out: string[] = [];
    // deno-lint-ignore no-explicit-any
    if (!d.money.some((m: any) => m.now)) out.push(`<p>${w.none}</p>`);
    for (const m of d.money) {
      const n = m.now ?? {}, b = m.before, c = m.currency;
      const amount = (label: string, k: string) => (Number(n[k] ?? 0) ? line(label, money(n[k], c)) : "");
      out.push(table(d.money.length > 1 ? c : w.sales, [
        line(w.sales, money(n.sales, c), b ? money(b.sales, c) : undefined),
        line(w.bills, String(n.bills ?? 0), b ? String(b.bills) : undefined),
        n.average ? line(w.average, money(n.average, c), b?.average ? money(b.average, c) : undefined) : "",
        amount(w.service, "service_charge"), amount(w.tax, "tax"), amount(w.tips, "tips"), amount(w.refunds, "refunds"),
        amount(w.discounts, "discount"), amount(w.uncollected, "uncollected"), amount(w.cancelled, "cancelled"), amount(w.short, "drawer_short"),
      ]));
      if (m.places.length > 1) {
        // deno-lint-ignore no-explicit-any
        out.push(table(w.places, m.places.map((x: any) => line([pick(x.brand_name_en, x.brand_name_ar), pick(x.name_en, x.name_ar)].filter(Boolean).join(" · "), money(x.sales, c)))));
      }
      // deno-lint-ignore no-explicit-any
      out.push(table(w.dishes, m.dishes.map((x: any) => line(`${pick(x.name_en, x.name_ar)} × ${x.quantity}`, money(x.sales, c)))));
    }
    const r = d.reviews ?? {};
    out.push(table(w.orders, [
      line(w.orders, String(d.orders ?? 0)),
      r.count ? line(w.reviews, fill(w.reviewsN, { average: Number(r.average).toFixed(1), n: r.count })) : "",
      r.open_cases ? line(w.cases, String(r.open_cases)) : "",
    ]));
    return out.join("");
  }

  const where = e.kind === "test" ? "" : place + (e.kind === "report" && !p.brand_en && !p.brand_ar ? `, ${w.group}` : "");
  const name = pick(e.name_en, e.name_ar);
  const button = appUrl
    ? `<p style="margin:24px 0"><a href="${esc(appUrl)}" style="background:#047857;color:#ffffff;padding:12px 20px;border-radius:8px;text-decoration:none;font-weight:bold">${w.open}</a></p>`
    : "";
  const why = e.kind === "test" ? "" : e.kind === "report" ? w.whyReport : w.why;
  const html = `<!doctype html><html lang="${e.language}" dir="${ar ? "rtl" : "ltr"}"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>${esc(title)}</title></head>` +
    `<body style="margin:0;background:#f1f5f9;color:#1e293b;font-family:Arial,sans-serif;font-size:16px;line-height:1.5"><div dir="${ar ? "rtl" : "ltr"}" style="max-width:560px;margin:0 auto;padding:16px">` +
    `<p style="color:#047857;font-weight:bold;font-size:18px;margin:8px 0">${ar ? "هلو زن" : "Hello-Zen"}</p><div style="background:#ffffff;border-radius:12px;padding:24px;text-align:start">` +
    `<h1 style="font-size:20px;margin:0 0 4px">${esc(title)}</h1><p style="color:#475569;margin:0 0 16px">${esc(where)}</p>` +
    (e.kind === "report" ? "" : `<p style="margin:0 0 16px">${w.hello}${name ? ` ${esc(name)}` : ""}${ar ? "،" : ","}</p>`) +
    `<p style="margin:0 0 16px">${esc(text)}</p>${more}${button}</div><p style="color:#475569;font-size:13px;margin:16px 8px">${why}</p></div></body></html>`;
  // A subject is one line, and says where: some people manage several branches.
  const subject = [title, where].filter(Boolean).join(" · ").replace(/[\r\n\u2066\u2069]+/g, " ").replace(/ {2,}/g, " ").trim().slice(0, 200);
  return { subject, html };
}
