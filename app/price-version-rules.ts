export type StoragePriceDraft = {
  category: string;
  age_start_days: number;
  age_end_days: number | null;
  daily_rate_per_unit: number;
  certified: boolean;
  source_clause: string | null;
  source_pdf_page: number | null;
};

export const storageCategories = ["NO_PROCESSING", "WAITING_PROCESSING", "PROCESSED_EXPORT", "GRADE_IMPROVEMENT", "REJECT", "EMPTY_BAGS"];

export function storagePriceUnit(category: string) {
  return category === "EMPTY_BAGS" ? "ETB / 50 empty bags / day" : "ETB / equivalent coffee bag / day";
}

export function validateStorageBands(bands: StoragePriceDraft[]): string | null {
  if (!bands.length) return "Add at least one storage band.";
  for (const band of bands) {
    if (!storageCategories.includes(band.category) || !Number.isInteger(band.age_start_days) || band.age_start_days < 1
      || (band.age_end_days !== null && (!Number.isInteger(band.age_end_days) || band.age_end_days < band.age_start_days))
      || !Number.isFinite(band.daily_rate_per_unit) || band.daily_rate_per_unit < 0
      || (band.source_pdf_page !== null && (!Number.isInteger(band.source_pdf_page) || band.source_pdf_page < 1 || band.source_pdf_page > 32767))) {
      return "Each storage band needs a category, valid whole-number days, a nonnegative rate and a valid source page.";
    }
  }
  for (const category of new Set(bands.map(band => band.category))) {
    const standard = bands.filter(band => band.category === category && !band.certified).sort((a, b) => a.age_start_days - b.age_start_days);
    if (!standard.length || standard[0].age_start_days !== 1) return `${category}: standard rates must start on day 1, including free days.`;
    if (standard.at(-1)?.age_end_days !== null) return `${category}: the final standard band must continue onward.`;
    for (let index = 1; index < standard.length; index++) {
      if (standard[index - 1].age_end_days === null || standard[index].age_start_days !== standard[index - 1].age_end_days! + 1) {
        return `${category}: standard bands must cover every day without gaps or overlaps.`;
      }
    }
    const certified = bands.filter(band => band.category === category && band.certified).sort((a, b) => a.age_start_days - b.age_start_days);
    for (let index = 1; index < certified.length; index++) {
      if (certified[index - 1].age_end_days === null || certified[index].age_start_days <= certified[index - 1].age_end_days!) {
        return `${category}: certified overrides must not overlap. Other days use standard rates.`;
      }
    }
  }
  return null;
}
