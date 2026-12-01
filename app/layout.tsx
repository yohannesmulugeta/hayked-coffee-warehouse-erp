import type { Metadata } from "next";
import { Geist } from "next/font/google";
import "./globals.css";
import "./warehouse-paper.css";

const geist = Geist({ variable: "--font-geist", subsets: ["latin"] });

export const metadata: Metadata = {
  title: "Hayked Coffee Warehouse ERP",
  description: "Agreement-aligned coffee warehouse operations for Hayked General Trading PLC.",
  icons: { icon: "/favicon.svg", shortcut: "/favicon.svg" },
};

export default function RootLayout({ children }: Readonly<{ children: React.ReactNode }>) {
  return <html lang="en"><body className={geist.variable}>{children}</body></html>;
}
