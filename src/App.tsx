export default function App() {
  return (
    <div className="min-h-dvh bg-canvas text-ink">
      <main className="mx-auto max-w-md px-4 py-10">
        <h1 className="text-3xl font-bold tracking-tight text-primary">
          GigsCourt
        </h1>
        <p className="mt-1 text-sm text-ink-muted">Early Access</p>

        <div className="mt-6 rounded-card border border-border bg-surface p-4 shadow-card">
          <p className="text-sm text-ink-muted">Theme check</p>
          <p className="mt-1 text-base font-semibold text-ink">
            Store card surface
          </p>
          <p className="mt-1 text-sm">
            <span className="text-rating">★</span>{" "}
            <span className="text-ink">4.7</span>{" "}
            <span className="text-ink-muted">(31)</span>
          </p>
        </div>
      </main>
    </div>
  )
}
