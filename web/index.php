<?php
declare(strict_types=1);

// Reads this instance's details from the EC2 instance metadata service (IMDSv2).
// The link-local endpoint needs no IAM role, credentials or AWS API call.
const IMDS = 'http://169.254.169.254/latest';

function imds(string $method, string $path, array $headers): string
{
    $context = stream_context_create(['http' => [
        'method' => $method,
        'header' => implode("\r\n", $headers),
        'timeout' => 1,
        'ignore_errors' => false,
    ]]);
    $value = @file_get_contents(IMDS . $path, false, $context);
    if ($value === false || $value === '') {
        throw new RuntimeException("IMDS request failed: $path");
    }
    return trim($value);
}

header('Content-Type: text/plain; charset=utf-8');
header('Cache-Control: no-store');
try {
    $token = imds('PUT', '/api/token', ['X-aws-ec2-metadata-token-ttl-seconds: 60']);
    $auth = ["X-aws-ec2-metadata-token: $token"];
    $instance = imds('GET', '/meta-data/instance-id', $auth);
    $region = imds('GET', '/meta-data/placement/region', $auth);
    $zone = imds('GET', '/meta-data/placement/availability-zone', $auth);
    echo "Hello from the Auto Scaling group\n",
        "Instance: $instance\n",
        "Region: $region\n",
        "AZ: $zone\n";
} catch (Throwable $error) {
    error_log('Instance metadata lookup failed: ' . $error->getMessage());
    http_response_code(503);
    echo "Service starting or unavailable\n";
}
