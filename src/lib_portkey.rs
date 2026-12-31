use chrono::{Datelike, Utc};
use serde::Deserialize;
use std::error::Error;

// ---------------------------------------------------------
// Internal structs for JSON deserialization
// ---------------------------------------------------------
#[derive(Deserialize)]
struct Workspace {
    slug: String,
}

#[derive(Deserialize)]
struct WorkspacesResponse {
    data: Vec<Workspace>,
}

#[derive(Deserialize)]
struct CostSummary {
    total: Option<f64>,
}

#[derive(Deserialize)]
struct CostResponse {
    summary: CostSummary,
}

// ---------------------------------------------------------
// Public structs to return structured data to the caller
// ---------------------------------------------------------
#[derive(Debug, Clone)]
pub struct PortkeyCostResult {
    pub total_usd: f64,
}

/// Fetches the Portkey cost since the start of the current month.
pub fn get_portkey_cost(
    api_key: &str,
    workspace: Option<&str>,
    virtual_key: Option<&str>,
) -> Result<PortkeyCostResult, Box<dyn Error>> {
    get_portkey_cost_from("https://api.portkey.ai", api_key, workspace, virtual_key)
}

fn get_portkey_cost_from(
    base_url: &str,
    api_key: &str,
    workspace: Option<&str>,
    virtual_key: Option<&str>,
) -> Result<PortkeyCostResult, Box<dyn Error>> {
    // Calculate dates matching the Fish `date -u` commands
    let now_utc = Utc::now();
    let start_of_month = format!("{:04}-{:02}-01T00:00:00Z", now_utc.year(), now_utc.month());
    let now = now_utc.format("%Y-%m-%dT%H:%M:%SZ").to_string();

    // Determine the list of workspaces to check
    let workspaces = if let Some(ws) = workspace {
        vec![ws.to_string()]
    } else {
        let res = ureq::get(&format!("{base_url}/v1/admin/workspaces"))
            .header("x-portkey-api-key", api_key)
            .call()?;

        if !res.status().is_success() {
            return Err("Failed to fetch workspaces".into());
        }

        let parsed_res: WorkspacesResponse = res.into_body().read_json()?;
        parsed_res.data.into_iter().map(|w| w.slug).collect()
    };

    let mut total_cents = 0.0;

    for ws in workspaces {
        // Build the URL with query parameters
        let mut url = format!(
            "{base_url}/v1/analytics/graphs/cost?time_of_generation_min={}&time_of_generation_max={}&workspace_slug={}",
            start_of_month, now, ws
        );

        if let Some(vk) = virtual_key {
            url.push_str(&format!("&virtual_key={}", vk));
        }

        let res = ureq::get(&url).header("x-portkey-api-key", api_key).call();

        match res {
            Ok(res) if res.status().is_success() => {
                let cost_res: CostResponse = res.into_body().read_json()?;
                let ws_cents = cost_res.summary.total.unwrap_or(0.0);
                total_cents += ws_cents;
            }
            _ => {
                eprintln!("Warning: failed to fetch cost for workspace '{}'", ws);
                continue;
            }
        }
    }

    let total_usd = total_cents / 100.0;

    Ok(PortkeyCostResult { total_usd })
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{BufRead, BufReader, Write};
    use std::net::TcpListener;
    use std::thread;
    use std::time::{Duration, Instant};

    fn mock_api(responses: Vec<&'static str>) -> (String, thread::JoinHandle<Vec<String>>) {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let base_url = format!("http://{}", listener.local_addr().unwrap());
        listener.set_nonblocking(true).unwrap();
        let server = thread::spawn(move || {
            let mut requests = Vec::new();
            for body in responses {
                let deadline = Instant::now() + Duration::from_secs(5);
                let mut stream = loop {
                    match listener.accept() {
                        Ok((stream, _)) => break stream,
                        Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => {
                            assert!(Instant::now() < deadline, "Expected API request timed out");
                            thread::sleep(Duration::from_millis(10));
                        }
                        Err(e) => panic!("Failed to accept API request: {e}"),
                    }
                };
                stream.set_nonblocking(false).unwrap();
                stream
                    .set_read_timeout(Some(Duration::from_secs(5)))
                    .unwrap();
                stream
                    .set_write_timeout(Some(Duration::from_secs(5)))
                    .unwrap();
                let mut reader = BufReader::new(&stream);
                let mut request = String::new();
                loop {
                    let mut line = String::new();
                    assert!(
                        reader.read_line(&mut line).unwrap() > 0,
                        "Incomplete request"
                    );
                    if line == "\r\n" {
                        break;
                    }
                    request.push_str(&line);
                }
                requests.push(request);
                drop(reader);
                write!(
                    stream,
                    "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                )
                .unwrap();
            }
            requests
        });
        (base_url, server)
    }

    #[test]
    fn aggregates_workspace_costs_and_converts_cents_to_usd() {
        let (base_url, server) = mock_api(vec![
            r#"{"data":[{"slug":"first"},{"slug":"second"}]}"#,
            r#"{"summary":{"total":125}}"#,
            r#"{"summary":{"total":250}}"#,
        ]);

        let result = get_portkey_cost_from(&base_url, "test-key", None, None);
        let requests = server.join().unwrap();

        assert_eq!(result.unwrap().total_usd, 3.75);
        assert!(requests[0].starts_with("GET /v1/admin/workspaces "));
        assert!(requests[1].contains("workspace_slug=first"));
        assert!(requests[2].contains("workspace_slug=second"));
        assert!(requests.iter().all(|r| {
            r.to_ascii_lowercase()
                .contains("x-portkey-api-key: test-key")
        }));
    }

    #[test]
    fn explicit_workspace_skips_discovery_and_includes_virtual_key() {
        let (base_url, server) = mock_api(vec![r#"{"summary":{"total":75.5}}"#]);

        let result =
            get_portkey_cost_from(&base_url, "test-key", Some("workspace"), Some("virtual"));
        let requests = server.join().unwrap();

        assert!((result.unwrap().total_usd - 0.755).abs() < 1e-10);
        assert!(requests[0].starts_with("GET /v1/analytics/graphs/cost?"));
        assert!(requests[0].contains("workspace_slug=workspace&virtual_key=virtual"));
    }

    #[test]
    fn missing_and_null_totals_contribute_zero() {
        let (base_url, server) = mock_api(vec![
            r#"{"data":[{"slug":"first"},{"slug":"second"}]}"#,
            r#"{"summary":{}}"#,
            r#"{"summary":{"total":null}}"#,
        ]);

        let result = get_portkey_cost_from(&base_url, "test-key", None, None);
        server.join().unwrap();

        assert_eq!(result.unwrap().total_usd, 0.0);
    }

    #[test]
    fn invalid_cost_response_returns_error() {
        let (base_url, server) = mock_api(vec![r#"{"summary":{"total":"invalid"}}"#]);

        let result = get_portkey_cost_from(&base_url, "test-key", Some("workspace"), None);
        server.join().unwrap();

        assert!(result.is_err());
    }
}
