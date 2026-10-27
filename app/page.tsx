
"use client";

import { useState } from "react";

export default function Home() {
  const [activeTab, setActiveTab] = useState("Overview");

  const tabs = ["Overview", "Jobs", "Payments", "Team"];

  return (
    <main className="min-h-screen bg-slate-950 text-slate-100">
      <aside className="fixed inset-y-0 left-0 hidden w-64 border-r border-white/10 bg-slate-900 p-6 md:block">
        <div className="mb-10">
          <h1 className="text-2xl font-bold tracking-tight">
            Pesa<span className="text-emerald-400">Flow</span>
          </h1>
          <p className="mt-2 text-sm text-slate-400">
            Service & payment control
          </p>
        </div>

        <p className="mb-3 text-xs font-semibold uppercase tracking-widest text-slate-500">
          Workspace
        </p>

        <nav className="space-y-2">
          {tabs.map((tab) => (
            <button
              key={tab}
              onClick={() => setActiveTab(tab)}
              className={`w-full rounded-xl px-4 py-3 text-left text-sm transition ${
                activeTab === tab
                  ? "bg-emerald-400/10 font-semibold text-emerald-300"
                  : "text-slate-400 hover:bg-white/5 hover:text-white"
              }`}
            >
              {tab}
            </button>
          ))}
        </nav>

        <div className="absolute bottom-6 left-6 right-6 rounded-2xl border border-white/10 bg-slate-800 p-4">
          <p className="text-sm font-semibold">Demo workspace</p>
          <p className="mt-1 text-xs leading-5 text-slate-400">
            Sample data only. Payments are not connected.
          </p>
        </div>
      </aside>

      <section className="md:ml-64">
        <header className="flex flex-wrap items-center justify-between gap-4 border-b border-white/10 px-6 py-5 md:px-10">
          <div>
            <p className="text-sm text-slate-400">Salon workspace / Demo</p>
            <h2 className="mt-1 text-xl font-semibold">{activeTab}</h2>
          </div>

          <div className="rounded-full border border-emerald-400/20 bg-emerald-400/10 px-4 py-2 text-sm text-emerald-300">
            ● System online
          </div>
        </header>

        <div className="p-6 md:p-10">
          <div className="mb-8">
            <p className="text-sm text-emerald-400">MONITOR YOUR BUSINESS</p>
            <h2 className="mt-2 text-3xl font-bold tracking-tight md:text-4xl">
              Know every shilling.
            </h2>
            <p className="mt-3 max-w-2xl leading-7 text-slate-400">
              Track salon services from client registration to verified
              M-Pesa payment, with a clear record of every job.
            </p>
          </div>

          <div className="grid gap-4 sm:grid-cols-2 xl:grid-cols-4">
            {[
              {
                label: "Jobs today",
                value: "24",
                note: "Sample activity",
              },
              {
                label: "Service value",
                value: "KSh 28,500",
                note: "Value of demo jobs",
              },
              {
                label: "Payments confirmed",
                value: "KSh 21,000",
                note: "Sample confirmed total",
              },
              {
                label: "Awaiting payment",
                value: "KSh 7,500",
                note: "Requires follow-up",
              },
            ].map((item) => (
              <div
                key={item.label}
                className="rounded-2xl border border-white/10 bg-slate-900 p-5"
              >
                <p className="text-sm text-slate-400">{item.label}</p>
                <p className="mt-4 text-2xl font-bold tracking-tight">
                  {item.value}
                </p>
                <p className="mt-2 text-xs text-slate-500">{item.note}</p>
              </div>
            ))}
          </div>

          <div className="mt-8 grid gap-6 xl:grid-cols-3">
            <div className="rounded-2xl border border-white/10 bg-slate-900 p-6 xl:col-span-2">
              <div className="flex flex-wrap items-center justify-between gap-3">
                <div>
                  <h3 className="text-lg font-semibold">Recent jobs</h3>
                  <p className="mt-1 text-sm text-slate-400">
                    Example service activity
                  </p>
                </div>
                <span className="rounded-full bg-white/5 px-3 py-1 text-xs text-slate-400">
                  Demo records
                </span>
              </div>

              <div className="mt-6 overflow-x-auto">
                <table className="w-full text-left text-sm">
                  <thead className="text-xs uppercase text-slate-500">
                    <tr className="border-b border-white/10">
                      <th className="pb-3 pr-4 font-medium">Job reference</th>
                      <th className="pb-3 pr-4 font-medium">Technician</th>
                      <th className="pb-3 pr-4 font-medium">Amount</th>
                      <th className="pb-3 font-medium">Status</th>
                    </tr>
                  </thead>
                  <tbody>
                    {[
                      ["261027-T02-001", "Technician 02", "KSh 2,500", "Paid"],
                      ["261027-T01-002", "Technician 01", "KSh 1,800", "Pending"],
                      ["261027-T03-003", "Technician 03", "KSh 3,200", "Paid"],
                      ["261027-T02-004", "Technician 02", "KSh 1,000", "Review"],
                    ].map((job) => (
                      <tr
                        key={job[0]}
                        className="border-b border-white/5 last:border-0"
                      >
                        <td className="whitespace-nowrap py-4 pr-4 font-medium">
                          {job[0]}
                        </td>
                        <td className="whitespace-nowrap py-4 pr-4 text-slate-400">
                          {job[1]}
                        </td>
                        <td className="whitespace-nowrap py-4 pr-4">
                          {job[2]}
                        </td>
                        <td className="whitespace-nowrap py-4">
                          <span
                            className={`rounded-full px-2.5 py-1 text-xs ${
                              job[3] === "Paid"
                                ? "bg-emerald-400/10 text-emerald-300"
                                : job[3] === "Pending"
                                  ? "bg-amber-400/10 text-amber-300"
                                  : "bg-sky-400/10 text-sky-300"
                            }`}
                          >
                            {job[3]}
                          </span>
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            </div>

            <div className="rounded-2xl border border-white/10 bg-slate-900 p-6">
              <h3 className="text-lg font-semibold">Accountability checks</h3>
              <p className="mt-1 text-sm text-slate-400">
                Example monitoring indicators
              </p>

              <div className="mt-6 space-y-5">
                <div className="flex items-start gap-3">
                  <span className="mt-1 h-2.5 w-2.5 rounded-full bg-amber-400" />
                  <div>
                    <p className="text-sm font-medium">Payment follow-up</p>
                    <p className="mt-1 text-xs leading-5 text-slate-400">
                      One example job is awaiting payment confirmation.
                    </p>
                  </div>
                </div>
                <div className="flex items-start gap-3">
                  <span className="mt-1 h-2.5 w-2.5 rounded-full bg-sky-400" />
                  <div>
                    <p className="text-sm font-medium">Photo review</p>
                    <p className="mt-1 text-xs leading-5 text-slate-400">
                      One example job is awaiting receptionist review.
                    </p>
                  </div>
                </div>
                <div className="flex items-start gap-3">
                  <span className="mt-1 h-2.5 w-2.5 rounded-full bg-emerald-400" />
                  <div>
                    <p className="text-sm font-medium">Payment verification</p>
                    <p className="mt-1 text-xs leading-5 text-slate-400">
                      Real payment verification will be added later.
                    </p>
                  </div>
                </div>
              </div>

              <div className="mt-8 rounded-xl border border-white/10 bg-slate-950 p-4">
                <p className="text-xs font-semibold uppercase tracking-wider text-slate-500">
                  Core principle
                </p>
                <p className="mt-2 text-sm leading-6 text-slate-300">
                  A payment request is not proof of payment. Only verified
                  transactions can clear a client.
                </p>
              </div>
            </div>
          </div>

          <footer className="mt-10 border-t border-white/10 pt-5 text-xs text-slate-500">
            PesaFlow · Early development preview · Sample data only
          </footer>
        </div>
      </section>
    </main>
  );
}
