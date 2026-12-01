const ethiopianDate = new Intl.DateTimeFormat("en-u-ca-ethiopic", {
  year: "numeric", month: "numeric", day: "numeric", timeZone: "Africa/Addis_Ababa",
});

export function currentCropSeasonStart(date = new Date()) {
  const year = ethiopianDate.formatToParts(date).find((part) => part.type === "year")?.value;
  const gregorianYear = Number(new Intl.DateTimeFormat("en", {
    year: "numeric", timeZone: "Africa/Addis_Ababa",
  }).format(date));
  for (const candidateYear of [gregorianYear, gregorianYear - 1]) {
    for (let day = 8; day <= 14; day += 1) {
      const candidate = new Date(Date.UTC(candidateYear, 8, day, 9));
      const parts = ethiopianDate.formatToParts(candidate);
      if (parts.find((part) => part.type === "year")?.value === year
        && parts.find((part) => part.type === "month")?.value === "1"
        && parts.find((part) => part.type === "day")?.value === "1") return candidateYear;
    }
  }
  throw new Error("The Ethiopian crop season could not be determined.");
}

export function cropSeasonLabel(startYear: number) {
  return `${startYear}–${startYear + 1}`;
}
