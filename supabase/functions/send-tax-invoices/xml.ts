// Writes an invoice (388) or credit note (381) in the form JoFotara wants:
// UBL 2.1 XML, amounts with six decimals. All amounts were worked out by the
// database (migration 20261225160000); nothing is rounded here.

export interface TaxLine {
  id: number;
  name: string;
  quantity: number;
  price: number; // one piece, before tax, with its share of the service charge
  discount: number;
  amount: number; // quantity x price - discount
  category?: "S" | "Z" | null; // S = taxed, Z = 0%. Empty for a company without sales tax
  rate?: number | null;
  tax: number;
}

export interface TaxDocument {
  id: string;
  kind: "invoice" | "credit_note";
  mode: "practice" | "live";
  number: string;
  counter: number;
  issue_date: string;
  seller: { name: string; tax_number: string; income_source: string; taxpayer: "sales" | "income" };
  lines: TaxLine[];
  reason?: string | null;
  original?: { id: string; number: string; total: number } | null;
  xml?: string | null; // what was sent before, when no answer came
  keys?: { client_id: string; secret_key: string } | null;
}

const escapes: Record<string, string> = { "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&apos;" };
// XML allows no control characters, not even escaped.
const esc = (s: string) => s.replace(/\p{Cc}/gu, " ").replace(/[&<>"']/g, (c) => escapes[c]);

// Added up in millionths, never as fractions.
const micro = (v: number) => Math.round(Number(v) * 1e6);
const sum = (lines: TaxLine[], of: (l: TaxLine) => number) => lines.reduce((s, l) => s + of(l), 0);
function six(m: number): string {
  const s = String(Math.abs(m)).padStart(7, "0");
  return `${m < 0 ? "-" : ""}${s.slice(0, -6)}.${s.slice(-6)}`;
}
const money = (tag: string, m: number) => `<cbc:${tag} currencyID="JO">${six(m)}</cbc:${tag}>`;

const category = (id: string, rate: number) =>
  `<cac:TaxCategory><cbc:ID schemeAgencyID="6" schemeID="UN/ECE 5305">${id}</cbc:ID><cbc:Percent>${rate}</cbc:Percent>` +
  `<cac:TaxScheme><cbc:ID schemeAgencyID="6" schemeID="UN/ECE 5153">VAT</cbc:ID></cac:TaxScheme></cac:TaxCategory>`;

export function toXml(d: TaxDocument): string {
  const taxed = d.seller.taxpayer === "sales";
  const credit = d.kind === "credit_note";
  // Credit notes of the general sales tax repeat some amounts.
  const full = taxed && credit;
  const discount = sum(d.lines, (l) => micro(l.discount));
  const tax = sum(d.lines, (l) => micro(l.tax));
  const net = sum(d.lines, (l) => micro(l.amount));
  const payable = net + tax;

  const groups = new Map<string, TaxLine[]>();
  for (const l of d.lines) groups.set(`${l.category} ${l.rate}`, [...(groups.get(`${l.category} ${l.rate}`) ?? []), l]);
  const subtotals = [...groups.values()].map((g) =>
    `<cac:TaxSubtotal>${money("TaxableAmount", sum(g, (l) => micro(l.amount)))}${money("TaxAmount", sum(g, (l) => micro(l.tax)))}` +
    `${category(g[0].category!, g[0].rate!)}</cac:TaxSubtotal>`
  ).join("");

  const line = (l: TaxLine) => `
<cac:InvoiceLine>
<cbc:ID>${l.id}</cbc:ID>
<cbc:InvoicedQuantity unitCode="PCE">${six(micro(l.quantity))}</cbc:InvoicedQuantity>
${money("LineExtensionAmount", micro(l.amount))}${taxed ? `
<cac:TaxTotal>${money("TaxAmount", micro(l.tax))}${money("RoundingAmount", micro(l.amount) + micro(l.tax))}
<cac:TaxSubtotal>${full ? money("TaxableAmount", micro(l.amount)) : ""}${money("TaxAmount", micro(l.tax))}${category(l.category!, l.rate!)}</cac:TaxSubtotal></cac:TaxTotal>` : ""}
<cac:Item><cbc:Name>${esc(l.name)}</cbc:Name></cac:Item>
<cac:Price>${money("PriceAmount", micro(l.price))}${full ? '<cbc:BaseQuantity unitCode="C62">1</cbc:BaseQuantity>' : ""}
<cac:AllowanceCharge><cbc:ChargeIndicator>false</cbc:ChargeIndicator><cbc:AllowanceChargeReason>DISCOUNT</cbc:AllowanceChargeReason>${money("Amount", micro(l.discount))}</cac:AllowanceCharge></cac:Price>
</cac:InvoiceLine>`;

  // The guests of a restaurant are not named: tax number 0. JoFotara asks for
  // a name only above 10,000 JOD.
  return `<?xml version="1.0" encoding="UTF-8"?>
<Invoice xmlns="urn:oasis:names:specification:ubl:schema:xsd:Invoice-2" xmlns:cac="urn:oasis:names:specification:ubl:schema:xsd:CommonAggregateComponents-2" xmlns:cbc="urn:oasis:names:specification:ubl:schema:xsd:CommonBasicComponents-2" xmlns:ext="urn:oasis:names:specification:ubl:schema:xsd:CommonExtensionComponents-2">
<cbc:ProfileID>reporting:1.0</cbc:ProfileID>
<cbc:ID>${esc(d.number)}</cbc:ID>
<cbc:UUID>${esc(d.id)}</cbc:UUID>
<cbc:IssueDate>${esc(d.issue_date)}</cbc:IssueDate>
<cbc:InvoiceTypeCode name="${taxed ? "012" : "011"}">${credit ? 381 : 388}</cbc:InvoiceTypeCode>
<cbc:DocumentCurrencyCode>JOD</cbc:DocumentCurrencyCode>
<cbc:TaxCurrencyCode>JOD</cbc:TaxCurrencyCode>${d.original ? `
<cac:BillingReference><cac:InvoiceDocumentReference><cbc:ID>${esc(d.original.number)}</cbc:ID><cbc:UUID>${esc(d.original.id)}</cbc:UUID><cbc:DocumentDescription>${six(micro(d.original.total))}</cbc:DocumentDescription></cac:InvoiceDocumentReference></cac:BillingReference>` : ""}
<cac:AdditionalDocumentReference><cbc:ID>ICV</cbc:ID><cbc:UUID>${d.counter}</cbc:UUID></cac:AdditionalDocumentReference>
<cac:AccountingSupplierParty><cac:Party>
<cac:PostalAddress><cac:Country><cbc:IdentificationCode>JO</cbc:IdentificationCode></cac:Country></cac:PostalAddress>
<cac:PartyTaxScheme><cbc:CompanyID>${esc(d.seller.tax_number)}</cbc:CompanyID><cac:TaxScheme><cbc:ID>VAT</cbc:ID></cac:TaxScheme></cac:PartyTaxScheme>
<cac:PartyLegalEntity><cbc:RegistrationName>${esc(d.seller.name)}</cbc:RegistrationName></cac:PartyLegalEntity>
</cac:Party></cac:AccountingSupplierParty>
<cac:AccountingCustomerParty><cac:Party>
<cac:PartyIdentification><cbc:ID schemeID="TN">0</cbc:ID></cac:PartyIdentification>
<cac:PostalAddress><cac:Country><cbc:IdentificationCode>JO</cbc:IdentificationCode></cac:Country></cac:PostalAddress>
<cac:PartyTaxScheme>${taxed ? "<cbc:CompanyID>0</cbc:CompanyID>" : ""}<cac:TaxScheme><cbc:ID>VAT</cbc:ID></cac:TaxScheme></cac:PartyTaxScheme>
<cac:PartyLegalEntity><cbc:RegistrationName>عميل نقدي</cbc:RegistrationName></cac:PartyLegalEntity>
</cac:Party></cac:AccountingCustomerParty>
<cac:SellerSupplierParty><cac:Party><cac:PartyIdentification><cbc:ID>${esc(d.seller.income_source)}</cbc:ID></cac:PartyIdentification></cac:Party></cac:SellerSupplierParty>${credit ? `
<cac:PaymentMeans><cbc:PaymentMeansCode listID="UN/ECE 4461">10</cbc:PaymentMeansCode><cbc:InstructionNote>${esc(d.reason ?? "")}</cbc:InstructionNote></cac:PaymentMeans>` : ""}
<cac:AllowanceCharge><cbc:ChargeIndicator>false</cbc:ChargeIndicator><cbc:AllowanceChargeReason>discount</cbc:AllowanceChargeReason>${money("Amount", discount)}</cac:AllowanceCharge>${taxed ? `
<cac:TaxTotal>${money("TaxAmount", tax)}${full ? subtotals : ""}</cac:TaxTotal>` : ""}
<cac:LegalMonetaryTotal>${money("TaxExclusiveAmount", net + discount)}${money("TaxInclusiveAmount", payable)}${money("AllowanceTotalAmount", discount)}${full ? money("PrepaidAmount", 0) : ""}${money("PayableAmount", payable)}</cac:LegalMonetaryTotal>${d.lines.map(line).join("")}
</Invoice>
`;
}
