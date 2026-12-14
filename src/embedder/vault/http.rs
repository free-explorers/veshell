//! The little HTTP needed to speak to `bw serve` over a private socket: one
//! JSON request at a time, on a connection kept open.

use std::io::{self, BufRead, BufReader, Read, Write};

use serde_json::Value;
use zeroize::Zeroizing;

/// The largest answer read.
const MAX_BODY: usize = 256 * 1024 * 1024;

pub struct Connection<S: Read + Write> {
    stream: BufReader<S>,
}

impl<S: Read + Write> Connection<S> {
    pub fn new(stream: S) -> Self {
        Self {
            stream: BufReader::new(stream),
        }
    }

    /// Answers the body, whatever the status: it says itself what went wrong.
    pub fn request(
        &mut self,
        method: &str,
        path: &str,
        body: Option<&Value>,
    ) -> io::Result<Zeroizing<Vec<u8>>> {
        let body = Zeroizing::new(match body {
            Some(body) => serde_json::to_vec(body)?,
            None => Vec::new(),
        });
        let stream = self.stream.get_mut();
        write!(
            stream,
            "{method} {path} HTTP/1.1\r\nHost: localhost:8087\r\nAccept: application/json\r\n\
             Content-Type: application/json\r\nContent-Length: {}\r\n\r\n",
            body.len()
        )?;
        stream.write_all(&body)?;
        stream.flush()?;
        self.read_answer()
    }

    fn read_answer(&mut self) -> io::Result<Zeroizing<Vec<u8>>> {
        if !self.line()?.starts_with("HTTP/1.1 ") {
            return Err(invalid("not an HTTP answer"));
        }
        let mut length = None;
        let mut is_chunked = false;
        loop {
            let line = self.line()?;
            if line.is_empty() {
                break;
            }
            let (name, value) = line.split_once(':').ok_or_else(|| invalid("bad header"))?;
            let value = value.trim();
            if name.eq_ignore_ascii_case("content-length") {
                length = Some(value.parse().map_err(|_| invalid("bad length"))?);
            } else if name.eq_ignore_ascii_case("transfer-encoding") {
                is_chunked = value.eq_ignore_ascii_case("chunked");
            }
        }
        let mut body = Zeroizing::new(Vec::new());
        if is_chunked {
            loop {
                let line = self.line()?;
                let size = line.split(';').next().unwrap_or_default().trim();
                let size = usize::from_str_radix(size, 16).map_err(|_| invalid("bad chunk"))?;
                self.read_into(&mut body, size)?;
                // What ends a chunk, or the (unused) trailers.
                while !self.line()?.is_empty() {}
                if size == 0 {
                    return Ok(body);
                }
            }
        }
        self.read_into(&mut body, length.ok_or_else(|| invalid("no length"))?)?;
        Ok(body)
    }

    fn read_into(&mut self, body: &mut Vec<u8>, size: usize) -> io::Result<()> {
        let start = body.len();
        if size > MAX_BODY - start {
            return Err(invalid("answer too large"));
        }
        body.resize(start + size, 0);
        self.stream.read_exact(&mut body[start..])
    }

    fn line(&mut self) -> io::Result<String> {
        let mut line = String::new();
        (&mut self.stream).take(16 * 1024).read_line(&mut line)?;
        match line.strip_suffix("\r\n") {
            Some(line) => Ok(line.to_owned()),
            None => Err(io::ErrorKind::UnexpectedEof.into()),
        }
    }
}

fn invalid(message: &'static str) -> io::Error {
    io::Error::new(io::ErrorKind::InvalidData, message)
}

/// [text] as a value in a URL's query.
pub fn encode(text: &str) -> String {
    let mut encoded = String::with_capacity(text.len());
    for byte in text.bytes() {
        if byte.is_ascii_alphanumeric() || b"-._~".contains(&byte) {
            encoded.push(byte as char);
        } else {
            encoded.push_str(&format!("%{byte:02X}"));
        }
    }
    encoded
}

#[cfg(test)]
mod tests {
    use super::*;

    struct Canned(io::Cursor<Vec<u8>>, Vec<u8>);

    impl Read for Canned {
        fn read(&mut self, buffer: &mut [u8]) -> io::Result<usize> {
            self.0.read(buffer)
        }
    }

    impl Write for Canned {
        fn write(&mut self, buffer: &[u8]) -> io::Result<usize> {
            self.1.write(buffer)
        }
        fn flush(&mut self) -> io::Result<()> {
            Ok(())
        }
    }

    fn connection(answer: &str) -> Connection<Canned> {
        Connection::new(Canned(io::Cursor::new(answer.into()), Vec::new()))
    }

    #[test]
    fn answers_follow_each_other_on_one_connection() {
        let mut connection = connection(
            "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\n{}\
             HTTP/1.1 400 Bad Request\r\nTransfer-Encoding: chunked\r\n\r\n\
             3\r\n{\"a\r\n4\r\n\":1}\r\n0\r\n\r\n",
        );
        assert_eq!(**connection.request("GET", "/a", None).unwrap(), *b"{}");
        assert_eq!(
            **connection.request("GET", "/b", None).unwrap(),
            *b"{\"a\":1}"
        );
        let sent = String::from_utf8(connection.stream.get_ref().1.clone()).unwrap();
        assert!(sent.starts_with("GET /a HTTP/1.1\r\nHost: localhost:8087\r\n"));
    }

    #[test]
    fn a_cut_or_oversized_answer_is_an_error() {
        for answer in [
            "",
            "HTTP/1.1 200 OK\r\nContent-Length: 9\r\n\r\n{}",
            "HTTP/1.1 200 OK\r\nContent-Length: 99999999999\r\n\r\n{}",
            "HTTP/1.1 200 OK\r\n\r\n",
        ] {
            assert!(connection(answer).request("GET", "/", None).is_err());
        }
    }

    #[test]
    fn query_values_are_encoded() {
        assert_eq!(
            encode("https://é.org/?a&b"),
            "https%3A%2F%2F%C3%A9.org%2F%3Fa%26b"
        );
    }
}
