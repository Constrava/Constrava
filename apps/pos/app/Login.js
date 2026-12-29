export default function Login({ onSubmit, msg }) {
  return <div className="login">
    <aside><p className="kicker">Counter sign-in</p><h1>Constrava POS</h1></aside>
    <form onSubmit={onSubmit}>
      <h2>Sign in</h2><p role="alert">{msg}</p>
      <label>Email<input name="email" type="email" autoComplete="username" required /></label>
      <label>Password<input name="password" type="password" minLength={8} autoComplete="current-password" required /></label>
      <button value="in">Sign in</button><button value="up" className="alt">Create account</button>
    </form>
  </div>
}
