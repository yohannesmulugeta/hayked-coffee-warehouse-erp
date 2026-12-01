// Rates confirmed by the warehouse on 30 November 2026.
export type AllowanceBasis = "UNPROCESSED" | "PROCESSED" | "REJECT";
export const allowanceRates: Record<AllowanceBasis, number> = { UNPROCESSED: 21, PROCESSED: 2.5, REJECT: 8 };
export type AllowanceInput = { lot: string; kg: number; basis: AllowanceBasis; rate?: number };
export function allowanceBasis(category: string | null | undefined, coffeeType: string): AllowanceBasis {
  if (category === "CLIENT_REJECT") return "REJECT";
  if (category === "ACCEPTED_PROCESSED" || coffeeType === "WASHED") return "PROCESSED";
  return "UNPROCESSED";
}
export function calculateInputAllowance(inputs: AllowanceInput[]) {
  const lines = inputs.map(input => {
    const rate = input.rate ?? allowanceRates[input.basis];
    if (!Number.isFinite(input.kg) || input.kg <= 0 || !Number.isFinite(rate) || rate < 0 || rate > 100) throw new Error("Invalid input allowance quantity or rate.");
    return { ...input, rate, allowedKg: input.kg * rate / 100 };
  });
  const inputKg = lines.reduce((sum, line) => sum + line.kg, 0);
  // Round once, after adding the individual allowances.
  const allowedKg = Math.round(lines.reduce((sum, line) => sum + line.allowedKg, 0) * 1000) / 1000;
  return { lines, inputKg, allowedKg, percent: inputKg ? allowedKg / inputKg * 100 : 0 };
}

export function buildReconciliationLines<T extends { category: string; quantityKg: number; warehouseSection: string; weighingReference: string; reason: string }>(
  inputKg: number, lines: T[], section: string, evidence: string, lossReason: string, lossLine: T,
) {
  const physical = lines.filter(line => line.category !== "PROCESS_LOSS").map(line => ({ ...line, warehouseSection: line.category === "CLIENT_REJECT" ? section : line.warehouseSection, weighingReference: evidence }));
  const difference = Math.round((inputKg - physical.reduce((sum, line) => sum + line.quantityKg, 0)) * 1000) / 1000;
  return { difference, lines: difference > 0 ? [...physical, { ...lossLine, quantityKg: difference, reason: lossReason }] : physical };
}

export function isSabiaSource(lot: { client_id: string; ownership_type?: string; lot_category?: string }, clientId: string) {
  return lot.client_id === clientId && lot.ownership_type === "CLIENT" && lot.lot_category === "CLIENT_REJECT";
}
